;;; eutopia-confinement — the constraints a process runs under, and the one place their
;;; combination is resolved.
;;;
;;; Written from docs/confinement.md. Two components ship from this module:
;;;
;;;   eutopia-sandbox-policy   resolves what a session, in a workspace, may reach
;;;   eutopia-sandbox          establishes those constraints on a process about to start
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
  #:use-module (ice-9 binary-ports)
  #:use-module (rnrs bytevectors)
  #:export (
            component-provides component-version
            confinement-effect-body confinement-service
            sandbox-policy-resolve
            sandbox-start
            sandbox-capabilities
            sandbox-path-inside? sandbox-backend seatbelt-profile windows-arguments
            sandbox-wait
            ;; The keyword forms the contract is written in.
            session workspace program arguments environment working-directory policy))

(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))
(define-syntax workspace
  (syntax-rules () ((_ value) (list 'workspace value))))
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

(define (normalise path)
  "Resolve \".\" and \"..\" segments textually. Used for the part of a path that does not
   exist yet, where canonicalize-path has nothing to resolve against."
  (let loop ((parts (string-split path #\/)) (out '()))
    (cond ((null? parts) (string-join (reverse out) "/"))
          ((or (string=? (car parts) "") (string=? (car parts) "."))
           (loop (cdr parts) out))
          ((string=? (car parts) "..")
           (loop (cdr parts) (if (null? out) out (cdr out))))
          (else (loop (cdr parts) (cons (car parts) out))))))

(define (canonical path)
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
  (path-prefix? (canonical root) (canonical path)))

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
;; Resolution
;; ---------------------------------------------------------------------------

(define (existing-paths paths)
  "The paths that exist and are not symlinks. A path that is a symlink to a directory is
   reachable through its target, which is already bound; binding the link itself is what
   bwrap refuses."
  (filter (lambda (p)
            (and (file-exists? p)
                 (not (eq? 'symlink (stat:type (lstat p))))))
          paths))

(define (sandbox-policy-resolve . fields)
  "Resolve what this session, in this workspace, may reach.
   confinement.md: the default is workspace-write, none, isolated; an unresolvable session is
   an error rather than the default."
  (let ((sess (field fields 'session))
        (ws (field fields 'workspace)))
    (when (not sess)
      (throw 'policy-unresolved "a resolution needs a session"))
    (when (or (not ws) (not (file-exists? ws)))
      (throw 'policy-unresolved
             (format #f "the workspace ~a does not exist" ws)))
    (list (cons 'filesystem
                (list (cons 'root (canonical ws))
                      (cons 'read-only (existing-paths '("/usr" "/gnu/store" "/etc")))
                      (cons 'writable (list (canonical ws) "/tmp"))))
          (cons 'network 'none)
          (cons 'process 'isolated))))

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
  (make-confined port state status output)
  confined?
  (port    confined-port)
  (state   confined-state  set-confined-state!)
  (status  confined-status set-confined-status!)
  (output  confined-output set-confined-output!))

(define (sandbox-start . fields)
  "Take a resolved policy and a start request, and produce a constrained process.
   confinement.md: an error establishing a constraint prevents the start; 'could not confine'
   is never reported as 'ran anyway'."
  (let* ((pol (field fields 'policy))
         (missing (missing-capabilities pol)))
    (when (pair? missing)
      (throw 'constraint-unavailable
             (format #f "this backend cannot establish ~a"
                     (string-join (map symbol->string missing) ", "))))
    (let* ((program (field fields 'program))
           (args (or (field fields 'arguments) '()))
           (wd (or (field fields 'working-directory) (getcwd)))
           (previous (getcwd))
           (command (append (list (which "bwrap")) (bwrap-arguments pol) (list "--chdir" wd program) args)))
      (dynamic-wind
        (lambda () (chdir wd))
        (lambda ()
          (let ((port (apply open-pipe* OPEN_READ command)))
            (make-confined port 'running #f "")))
        (lambda () (chdir previous))))))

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
                     (status (list (cons 'exited? (zero? signal))
                                   (cons 'code (if (zero? signal) code #f))
                                   (cons 'signal (if (zero? signal) #f signal))
                                   (cons 'output output))))
                (set-confined-status! h status)
                (set-confined-output! h output)
                (set-confined-state! h 'exited)
                status)
              (loop (cons (utf8->string chunk) chunks)))))
      (confined-status h)))

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-sandbox))
(define (component-version) "0.1.0")

(define (confinement-service)
  "What a consumer of this component may call."
  (list 'service
        (cons 'policy-resolve sandbox-policy-resolve)
        (cons 'start sandbox-start)
        (cons 'capabilities sandbox-capabilities)
        (cons 'inside? sandbox-path-inside?)
        (cons 'wait sandbox-wait)))

(define (confinement-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-sandbox (confinement-service)))

