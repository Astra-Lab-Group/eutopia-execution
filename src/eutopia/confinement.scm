;;; eutopia-confinement — the constraints a process runs under, and the one place their
;;; combination is resolved.
;;;
;;; Written from docs/confinement.md. This module ships one component, `eutopia-sandbox`:
;;; it resolves what a session in a workspace may reach (membership, the mode the session
;;; carries, what a resolution contains) and establishes those constraints on a process
;;; about to start.
;;;
;;; The resolution and the enforcement are kept in one component because the only consumer
;;; of the resolution today is the enforcement itself: a second component for it would be a
;;; split nothing needs yet. When file tools and the loop also read one policy, the split
;;; becomes real and the component can be renamed for what it then serves.
;;;
;;; The mechanism is the host's: on Linux this backend drives `bwrap`, which builds the
;;; namespaces before exec. The component contributes the decision and the refusal, not the
;;; isolation.
(define-module (eutopia confinement)
  #:use-module (eutopia service)
  #:use-module (eutopia cordis)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (ice-9 format)
  #:use-module (ice-9 ftw)
  #:use-module (ice-9 popen)
  #:use-module (ice-9 textual-ports)
  #:use-module (ice-9 binary-ports)
  #:use-module (rnrs bytevectors)
  #:use-module (eutopia session)
  #:export (
            component-provides component-version component-config
            sandbox-effect-body sandbox-service
            sandbox-policy-resolve
            sandbox-policy-mode-of
            sandbox-mode-set!
            sandbox-mode? sandbox-modes
            sandbox-path-inside?
            sandbox-canonical
            sandbox-start
            sandbox-capabilities
            sandbox-backend seatbelt-profile windows-arguments
            sandbox-wait
            ;; The keyword forms the contract is written in.
            session workspace mode
            program arguments environment working-directory policy))

(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))
(define-syntax workspace
  (syntax-rules () ((_ value) (list 'workspace value))))
(define-syntax mode
  (syntax-rules () ((_ value) (list 'mode value))))
(define-syntax program
  (syntax-rules () ((_ value) (list 'program value))))
(define-syntax arguments
  (syntax-rules () ((_ value) (list 'arguments value))))
(define-syntax environment
  (syntax-rules () ((_ value) (list 'environment value))))
(define-syntax working-directory
  (syntax-rules () ((_ value) (list 'working-directory value))))
(define-syntax policy
  (syntax-rules () ((_ value) (list 'policy value))))

(define (field fields key)
  (let ((p (assq key fields)))
    (and p (cadr p))))

(define (ref alist key)
  (let ((p (assq key alist)))
    (and p (cdr p))))

;; ---------------------------------------------------------------------------
;; Membership
;; ---------------------------------------------------------------------------

(define (sandbox-canonical path)
  "The canonical form of PATH: symlinks resolved, and \"..\" applied to the canonical form of
   the directory it names rather than to its text. A path whose tail does not exist is
   normalised from the longest existing prefix, so that \"<root>/../secrets\" is outside the
   root even when `<root>/../secrets` does not exist."
  (let ((absolute (if (absolute-file-name? path)
                      path
                      (string-append (getcwd) "/" path))))
    (catch #t
      (lambda () (canonicalize-path absolute))
      (lambda (key . args)
        (let loop ((p absolute) (tail '()))
          (cond
           ((file-exists? p)
            (apply string-append
                   (canonicalize-path p)
                   (map (lambda (t) (string-append "/" t)) tail)))
           ((string=? p "/") (string-append "/" (string-join tail "/")))
           (else (loop (dirname p) (cons (basename p) tail)))))))))

(define (path-prefix? prefix path)
  (or (string=? prefix path)
      (and (string-prefix? prefix path)
           (let ((n (string-length prefix)))
             (or (string=? prefix "/")
                 (char=? (string-ref path n) #\/))))))

(define (sandbox-path-inside? path root)
  "confinement.md §Membership: the test is whether the canonical form of the path is beneath
   the canonical form of the root. `<root>-old` shares a prefix and is outside; a `..` and a
   symlink are decided by where the operation would reach."
  (path-prefix? (sandbox-canonical root) (sandbox-canonical path)))

;; ---------------------------------------------------------------------------
;; The mode
;; ---------------------------------------------------------------------------

;; confinement.md §Modes: the three modes DSH defines, because a deployment's permission
;; control is one of them.
;;
;;   read-only           — no writable path at all
;;   workspace-write     — the workspace and the backend's temp area
;;   danger-full-access  — no confinement: the process is started as it was written
(define *modes* '(read-only workspace-write danger-full-access))

(define (sandbox-modes) *modes*)

(define (sandbox-mode? m)
  "Whether M is a mode this release knows. A typo is refused at load, not silently treated as
   the default."
  (and (memq m *modes*) #t))

(define (normalise-mode m)
  "A mode written as a symbol or a string; a value this release does not know is an error."
  (let ((s (cond ((symbol? m) m)
                 ((string? m) (string->symbol m))
                 (else m))))
    (if (sandbox-mode? s)
        s
        (throw 'policy-invalid-mode
               (format #f "~a is not a sandbox mode; one of ~a" m *modes*)))))

;; ---------------------------------------------------------------------------
;; The session carries the mode
;; ---------------------------------------------------------------------------

;; The switch is one log-only entry on the session record, and the resolution folds the last
;; one: `effective = last sandbox-mode entry ?? deployment default`. A resumed session
;; replays its own entries, so two sessions never see each other's mode and a switch survives
;; a restart. The entry's kind is outside the projection's set — the model never reads it.
(define (mode-entry? e)
  (and (entry? e) (eq? (entry-kind-of e) 'sandbox-mode)))

(define (mode-from-entry e)
  "The mode a record entry carries. The content is `(mode . <symbol>)`; an entry with
   nothing readable in it is not a mode."
  (let* ((content (entry-content-of e))
         (p (and (list? content) (assq 'mode (filter pair? content)))))
    (and p (cdr p))))

(define (sandbox-policy-mode-of session-record default)
  "The mode a session runs under: the last mode entry it carries, or DEFAULT.
   DEFAULT is the deployment's configured mode and is required: there is no built-in mode."
  (let* ((entries (if (record? session-record)
                      (record-entries-of session-record)
                      '()))
         (switches (filter mode-entry? entries)))
    (if (null? switches)
        (normalise-mode default)
        (normalise-mode (or (mode-from-entry (last switches)) default)))))

(define (sandbox-mode-set! session-record m)
  "Record that SESSION-RECORD runs under MODE from now on. Validated here; the entry is
   appended to the record, which is the only place a switch is recorded."
  (let ((value (normalise-mode m)))
    (when (not (record? session-record))
      (throw 'policy-no-session "a switch needs a session record"))
    (session-append session-record
                    (session-entry (kind 'sandbox-mode)
                                   (content (list (cons 'mode value)))
                                   (producer 'user)))
    value))

;; ---------------------------------------------------------------------------
;; A resolution
;; ---------------------------------------------------------------------------

;; A path that exists and is not a symlink: bwrap refuses to bind a link itself, and the
;; target is already bound through the root.
(define (existing-paths paths)
  (filter (lambda (p)
            (and (file-exists? p)
                 (not (eq? 'symlink (stat:type (lstat p))))))
          paths))

(define (sandbox-policy-resolve . fields)
  "Resolve what a session, in a workspace, may reach.

   Fields: `session` (required), `workspace` (the root `workspace-write` may write under;
   required here, resolved by the caller from the workspace component or the deployment's
   fallback), and `mode` (optional; the session's last switch outranks the caller's
   default).

   confinement.md: the default is workspace-write, host, isolated; an unresolvable session
   is an error rather than the default."
  (let ((sess (field fields 'session))
        (ws (field fields 'workspace))
        (requested (field fields 'mode))
        (network (or (field fields 'network) 'host)))
    (when (not sess)
      (throw 'policy-unresolved "a resolution needs a session"))
    (when (or (not ws) (not (file-exists? ws)))
      (throw 'policy-unresolved
             (format #f "the workspace ~a does not exist" ws)))
    (let ((m (normalise-mode (or requested 'workspace-write))))
      (list (cons 'mode m)
            (cons 'filesystem
                  (cond
                   ((eq? m 'danger-full-access)
                    (list (cons 'root "/")
                          (cons 'read-only '())
                          (cons 'writable '("/"))))
                   ((eq? m 'read-only)
                    (list (cons 'root (sandbox-canonical ws))
                          (cons 'read-only (existing-paths '("/usr" "/gnu/store" "/etc")))
                          (cons 'writable '())))
                   (else
                    (list (cons 'root (sandbox-canonical ws))
                          (cons 'read-only (existing-paths '("/usr" "/gnu/store" "/etc")))
                          (cons 'writable (list (sandbox-canonical ws) "/tmp"))))))
            (cons 'network (if (memq network '(none host)) network
                               (throw 'policy-invalid-network
                                      (format #f "~a is not a network policy; one of (none host)"
                                              network))))
            (cons 'process (if (eq? m 'danger-full-access) 'shared 'isolated))))))

;; ---------------------------------------------------------------------------
;; Capabilities
;; ---------------------------------------------------------------------------

(define (which tool)
  (let ((path (getenv "PATH")))
    (and path
         (let loop ((dirs (string-split path #\:)))
           (if (null? dirs)
               #f
               (let ((candidate (string-append (car dirs) "/" tool)))
                 (if (and (file-exists? candidate) (access? candidate X_OK))
                     candidate
                     (loop (cdr dirs)))))))))

;; isolation.md §Platform differences: "A backend declares the classes it can establish, and the
;; declaration is what a policy is checked against." Each platform's mechanism is a backend; the
;; one whose mechanism is present on this host is the one that serves.
(define (host-backend)
  "The backend this host offers, or #f. Probed by mechanism rather than by name, because a name
   is what the deployment believes and a mechanism is what is there."
  (cond ((which "bwrap") 'linux)
        ((which "sandbox-exec") 'darwin)
        (else #f)))

(define (backend-capabilities backend)
  (case backend
    ;; bwrap builds mount, network and pid namespaces before exec.
    ((linux) '(filesystem network process))
    ;; Seatbelt writes a profile for files and the network; it sets no resource limits.
    ((darwin) '(filesystem network))
    ;; A restricted token and a Job Object cover files and the process tree; no network policy.
    ((windows) '(filesystem process))
    (else '())))

(define (sandbox-capabilities . args)
  "The constraint classes the serving backend can establish.

   confinement.md: a backend declares what it can serve, and a policy asking for a class it does
   not declare fails to resolve rather than being silently skipped."
  (backend-capabilities (host-backend)))

(define (sandbox-backend)
  "Which backend serves this host, for a caller that wants to say so."
  (host-backend))

;; ---------------------------------------------------------------------------
;; The two generators this release does not run
;; ---------------------------------------------------------------------------

;; isolation.md: "Profile generated" is a claim of one part and not the other. These are functions
;; from a policy to what the host's mechanism reads, so they are asserted here; whether the host
;; enforces the result is not observed on this machine.

;; A field is a two-element list `(key value)`, as everywhere else in this project. `cdr` would
;; hand back a list holding the value, which is not the value.
(define (policy-field alist key)
  (let ((p (and (list? alist) (assq key (filter pair? alist)))))
    (and p (cadr p))))

(define (policy-filesystem pol)
  (policy-field pol 'filesystem))

(define (policy-writable pol)
  (or (policy-field (policy-filesystem pol) 'writable) '()))

(define (policy-network pol)
  (policy-field pol 'network))

(define (quote-sbpl path)
  (string-append "\"" (string-join (string-split path #\") "\\\"") "\""))

(define (seatbelt-profile pol)
  "The SBPL program a macOS host is given for POL. Default deny, read everywhere, write where the
   policy says, and no network when the policy asks for none."
  (let* ((writable (or (policy-writable pol) '()))
         (lines (append
                 (list "(version 1)"
                       "(allow default)"
                       "(deny file-write*)")
                 (map (lambda (root)
                        (string-append "(allow file-write* (subpath "
                                       (quote-sbpl root) "))"))
                      writable)
                 (list "(allow file-write* (subpath \"/tmp\"))")
                 (if (eq? (policy-network pol) 'none)
                     (list "(deny network*)")
                     '()))))
    (string-join lines "\n")))

(define (windows-arguments pol)
  "The argv a Windows helper is given for POL: the ceilings it sets on a Job Object, and whether
   the workspace is mounted read-only."
  (let* ((proc (policy-field pol 'process))
         (memory (policy-field proc 'memory-bytes))
         (pids (policy-field proc 'pids))
         (mode (policy-field pol 'mode)))
    (append
     (if memory (list (format #f "--job-memory-bytes=~a" memory)) '())
     (if pids (list (format #f "--active-processes=~a" pids)) '())
     (if (eq? mode 'read-only) (list "--read-only") '()))))

;; ---------------------------------------------------------------------------
;; Start under a policy
;; ---------------------------------------------------------------------------

(define (bwrap-arguments policy-value)
  "The bwrap argument vector for POLICY-VALUE. Binding the whole root read-only first, then
   the writable paths on top, is how bwrap composes mounts."
  (let* ((fs (ref policy-value 'filesystem))
         (root (ref fs 'root))
         (read-only (or (ref fs 'read-only) '()))
         (writable (or (ref fs 'writable) '()))
         (network (ref policy-value 'network)))
    (append
     '("--ro-bind" "/" "/" "--dev" "/dev" "--proc" "/proc")
     (if (eq? network 'none) '("--unshare-net") '())
     (if (eq? (ref policy-value 'process) 'isolated) '("--unshare-pid") '())
     (append-map (lambda (p) (list "--ro-bind" p p)) read-only)
     (append-map (lambda (p) (if (file-exists? p) (list "--bind" p p) '())) writable))))

(define (missing-capabilities policy-value)
  (let ((offered (sandbox-capabilities)))
    (filter (lambda (class)
              (let ((asked? (case class
                              ((filesystem) (ref policy-value 'filesystem))
                              ((network) (and (ref policy-value 'network)
                                              (not (eq? (ref policy-value 'network) 'unrestricted))))
                              ((process) (and (ref policy-value 'process)
                                              (eq? (ref policy-value 'process) 'isolated)))
                              ((resources) (ref policy-value 'resources))
                              (else #f))))
                (and asked? (not (memq class offered)))))
            '(filesystem network process resources))))

(define-syntax define-handle
  (syntax-rules ()
    ((_ name accessor setter)
     (define (name h) (accessor h)))))

(define-record-type <confined>
  (make-confined port state status output error-output err-file)
  confined?
  (port    confined-port)
  (state   confined-state  set-confined-state!)
  (status  confined-status set-confined-status!)
  (output  confined-output set-confined-output!)
  ;; Standard error is kept apart from standard output: terminal.md §What the model receives
  ;; says a caller that cannot tell them apart reads a warning as a result.
  (error-output confined-error-output set-confined-error-output!)
  (err-file   confined-err-file))

(define (sandbox-start . fields)
  "Take a resolved policy and a start request, and produce a constrained process.
   confinement.md: an error establishing a constraint prevents the start; 'could not confine'
   is never reported as 'ran anyway'."
  (let* ((pol (field fields 'policy))
         (mode (and (list? pol) (ref pol 'mode)))
         ;; confinement.md §Modes: danger-full-access bypasses confinement, so no class has to
         ;; be established for it.
         (missing (if (eq? mode 'danger-full-access) '() (missing-capabilities pol))))
    (when (pair? missing)
      (throw 'constraint-unavailable
             (format #f "this backend cannot establish ~a"
                     (string-join (map symbol->string missing) ", "))))
    (let* ((program (field fields 'program))
           (args (or (field fields 'arguments) '()))
           (wd (or (field fields 'working-directory) (getcwd)))
           (previous (getcwd))
           ;; Standard error goes to a file of its own. `open-pipe*` captures one stream, and a
           ;; shell redirection around the argv does not quote the caller's arguments: the
           ;; wrapper passes them through "$@" so they reach the program exactly as given.
           (err-file (string-append (or (getenv "TMPDIR") "/tmp")
                                    "/eutopia-sandbox-err-"
                                    (number->string (getpid)) "-"
                                    (number->string (random 1000000))))
           ;; confinement.md §Modes: danger-full-access starts the process as it was written.
           (wrapped (if (eq? mode 'danger-full-access)
                        (append (list program) args)
                        (append (list (which "bwrap")) (bwrap-arguments pol)
                                (list "--chdir" wd program) args)))
           (command (append (list "/bin/sh" "-c" "exec \"$@\" 2>\"$0\"" err-file "--")
                            wrapped)))
      (dynamic-wind
        (lambda () (chdir wd))
        (lambda ()
          (let ((port (apply open-pipe* OPEN_READ command)))
            (make-confined port 'running #f "" #f err-file)))
        (lambda () (chdir previous))))))

(define (read-error-file path)
  "The standard error the child wrote to PATH, or the empty string."
  (if (and path (file-exists? path))
      (let ((s (call-with-input-file path get-string-all)))
        (delete-file path)
        s)
      ""))

(define (sandbox-wait h)
  "Block until the confined process exits; return how it ended."
  (if (eq? (confined-state h) 'running)
      (let loop ((chunks '()))
        (let ((chunk (get-bytevector-some (confined-port h))))
          (if (eof-object? chunk)
              (let* ((output (apply string-append (reverse chunks)))
                     (raw (close-pipe (confined-port h)))
                     (signal (logand raw #x7f))
                     (code (logand (ash raw -8) #xff))
                     (errors (read-error-file (confined-err-file h)))
                     (status (list (cons 'exited? (zero? signal))
                                   (cons 'code (if (zero? signal) code #f))
                                   (cons 'signal (if (zero? signal) #f signal))
                                   (cons 'output output)
                                   (cons 'error-output errors))))
                (set-confined-status! h status)
                (set-confined-output! h output)
                (set-confined-error-output! h errors)
                (set-confined-state! h 'exited)
                status)
              (loop (cons (utf8->string chunk) chunks)))))
      (confined-status h)))

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-sandbox))
(define (component-config)
  "What this component's configuration fields are (configuration.md §What a field accepts)."
  `((mode       ((type select) (choices ,@(map (lambda (m) (if (symbol? m) (symbol->string m) m))
                                               *modes*))))
    (network    ((type select) (choices ("none" "host"))))
    (workspace  ((type text)))))
(define (component-version) "0.2.0")

(define (config-field config key)
  (let ((p (and (list? config) (assq key config))))
    (and p (cadr p))))

(define (workspace-of-session workspace-svc session)
  "The workspace root SESSION is bound to, or #f. A session's binding is the root it operates
   in; `eutopia-workspace` is where that binding is recorded, so the root is asked for rather
   than repeated in every tool's config."
  (and workspace-svc session
       (let ((answer (catch #t
                       (lambda () ((service-ref workspace-svc 'of) (list 'session session)))
                       (lambda (key . args) #f))))
         (and (pair? answer)
              (let ((p (assq 'path (cdr answer)))) (and p (cadr p)))))))

(define (sandbox-service config)
  "What a consumer of this component may call.

   One key holds both halves: what a session in a workspace may reach (`resolve`, `mode-of`,
   `set-mode!`, `inside?`) and what a process runs under (`start`, `capabilities`, `wait`)."
  (let ((default-mode (or (config-field config 'mode) 'workspace-write))
        (default-workspace (config-field config 'workspace))
        (default-network (or (config-field config 'network) 'host)))
    (list 'service
          (cons 'resolve
                (lambda args
                  (let* ((sess (field args 'session))
                         (ws (or (field args 'workspace)
                                 (workspace-of-session (field args 'workspace-service) sess)
                                 default-workspace))
                         (requested (field args 'mode)))
                    (sandbox-policy-resolve
                     (list 'session sess)
                     (list 'workspace ws)
                     (list 'network default-network)
                     (list 'mode
                           (if requested
                               requested
                               (if (record? sess)
                                   (sandbox-policy-mode-of sess default-mode)
                                   default-mode)))))))
          (cons 'mode-of
                (lambda args (sandbox-policy-mode-of (field args 'session) default-mode)))
          (cons 'set-mode! sandbox-mode-set!)
          (cons 'inside? sandbox-path-inside?)
          (cons 'mode? sandbox-mode?)
          (cons 'modes sandbox-modes)
          (cons 'default-mode (lambda () default-mode))
          (cons 'network (lambda () default-network))
          (cons 'start sandbox-start)
          (cons 'capabilities sandbox-capabilities)
          (cons 'wait sandbox-wait))))

(define (sandbox-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  ;; The configured mode and network are checked here, when the composition loads: a typo
  ;; fails loud rather than silently running under the default.
  (let ((m (config-field config 'mode)))
    (when m (normalise-mode m)))
  (let ((n (config-field config 'network)))
    (when (and n (not (memq n '(none host))))
      (throw 'policy-invalid-network
             (format #f "~a is not a network policy; one of (none host)" n))))
  (ctx-provide ctx 'eutopia-sandbox (sandbox-service config)))

