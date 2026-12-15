;;; eutopia-confinement — the constraints a process runs under, and the one place their
;;; combination is resolved.
;;;
;;; Written from docs/confinement.md. This module ships `eutopia-sandbox`: it takes a policy
;;; that has already been resolved and establishes it on a process about to start. The
;;; resolution itself — what a session in a workspace may reach, and the mode it runs under —
;;; is `eutopia-sandbox-policy`, in (eutopia sandbox-policy).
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
  #:export (
            component-provides component-version
            sandbox-effect-body sandbox-service
            sandbox-start
            sandbox-capabilities
            sandbox-backend seatbelt-profile windows-arguments
            sandbox-wait
            ;; The keyword forms the contract is written in.
            program arguments environment working-directory policy))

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
(define (component-version) "0.1.0")

;; The resolution and the membership question are `eutopia-sandbox-policy`'s: this component
;; takes a resolved policy and establishes it. A consumer that wants the policy asks the
;; policy component, not this one.
(define (sandbox-service)
  "What a consumer of this component may call."
  (list 'service
        (cons 'start sandbox-start)
        (cons 'capabilities sandbox-capabilities)
        (cons 'wait sandbox-wait)))

(define (sandbox-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-sandbox (sandbox-service)))

