;;; eutopia-sandbox-policy — what a session, in a workspace, may reach.
;;;
;;; Written from docs/confinement.md §Two components, one answer and §What a resolution
;;; contains, and §Membership. The component resolves one answer; it installs no constraint
;;; and starts no process.
;;;
;;; The split from `eutopia-sandbox` exists because several enforcers read one answer: a file
;;; tool writing a path, a terminal running a command, and a program-to-tool executor all
;;; need to know what "outside the workspace" means, and none of them may derive it. They
;;; read the same resolved policy and enforce it in their own dialect.
;;;
;;; The mode a session runs under lives in the session record: the switch is one log-only
;;; `sandbox-mode` entry, and the resolution folds the last one. `mode` in the component's
;;; config is the deployment default a session starts from.

(define-module (eutopia sandbox-policy)
  #:use-module (eutopia service)
  #:use-module (eutopia cordis)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:use-module (eutopia session)
  #:export (component-provides component-version
            sandbox-policy-effect-body sandbox-policy-service
            sandbox-policy-resolve
            sandbox-policy-mode-of
            sandbox-mode-set!
            sandbox-mode? sandbox-modes
            sandbox-path-inside?
            sandbox-canonical
            ;; The keyword forms the contract is written in.
            session workspace mode))

(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))
(define-syntax workspace
  (syntax-rules () ((_ value) (list 'workspace value))))
(define-syntax mode
  (syntax-rules () ((_ value) (list 'mode value))))

(define (field fields key)
  (let ((p (assq key fields)))
    (and p (cadr p))))

;; ---------------------------------------------------------------------------
;; A field of a resolution
;; ---------------------------------------------------------------------------

(define (ref alist key)
  (let ((p (and (list? alist) (assq key (filter pair? alist)))))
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
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-sandbox-policy))
(define (component-version) "0.1.0")

(define (config-field config key)
  (let ((p (and (list? config) (assq key config))))
    (and p (cadr p))))

(define (sandbox-policy-service config)
  "What a consumer of this component may call."
  (let ((default-mode (or (config-field config 'mode) 'workspace-write))
        (default-workspace (config-field config 'workspace))
        (default-network (or (config-field config 'network) 'host)))
    (list 'service
          (cons 'resolve
                (lambda args
                  (let* ((sess (field args 'session))
                         (ws (or (field args 'workspace) default-workspace))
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
                (lambda args
                  (sandbox-policy-mode-of (field args 'session) default-mode)))
          (cons 'set-mode! sandbox-mode-set!)
          (cons 'inside? sandbox-path-inside?)
          (cons 'mode? sandbox-mode?)
          (cons 'modes sandbox-modes)
          (cons 'default-mode (lambda () default-mode))
          (cons 'network (lambda () default-network)))))

(define (sandbox-policy-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  ;; The configured mode is checked here, when the composition loads: a typo fails loud.
  (let ((m (config-field config 'mode)))
    (when m (normalise-mode m)))
  (let ((n (config-field config 'network)))
    (when (and n (not (memq n '(none host))))
      (throw 'policy-invalid-network
             (format #f "~a is not a network policy; one of (none host)" n))))
  (ctx-provide ctx 'eutopia-sandbox-policy (sandbox-policy-service config)))
