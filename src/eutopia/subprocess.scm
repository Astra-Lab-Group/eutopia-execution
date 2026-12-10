;;; eutopia-subprocess — starting a program, and owning its lifetime.
;;;
;;; Written from docs/process.md. The component starts a program with an argument vector and
;;; an explicit environment, hands back a handle, and reports how the process ended. It does
;;; not interpret a command line, decide whether the program may run, or present output.
;;;
;;; `open-pipe*` is used rather than `open-input-pipe` because the latter runs a shell: this
;;; component must hand the kernel an argument vector, not a command line.

(define-module (eutopia subprocess)
  #:use-module (eutopia cordis)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-11)
  #:use-module (ice-9 binary-ports)
  #:use-module (rnrs bytevectors)
  #:use-module (ice-9 format)
  #:use-module (ice-9 popen)
  #:export (
            component-provides component-version
            subprocess-effect-body subprocess-service service-ref
            subprocess-start
            subprocess-wait
            subprocess-stop
            subprocess-exited?
            subprocess-status
            handle?
            ;; The keyword forms the contract is written in.
            program arguments environment working-directory stdio capture-limit))

;; ---------------------------------------------------------------------------
;; The contract's keyword forms
;; ---------------------------------------------------------------------------

(define-syntax program
  (syntax-rules () ((_ value) (list 'program value))))
(define-syntax arguments
  (syntax-rules () ((_ value) (list 'arguments value))))
(define-syntax environment
  (syntax-rules () ((_ value) (list 'environment value))))
(define-syntax working-directory
  (syntax-rules () ((_ value) (list 'working-directory value))))
(define-syntax stdio
  (syntax-rules () ((_ value) (list 'stdio value))))
(define-syntax capture-limit
  (syntax-rules () ((_ value) (list 'capture-limit value))))

(define (field fields key)
  (let ((p (assq key fields)))
    (and p (cadr p))))

;; ---------------------------------------------------------------------------
;; The two resolution errors
;; ---------------------------------------------------------------------------

(define (raise-not-found name searched)
  (throw 'subprocess-not-found
         (format #f "program ~a was not found in the search path (~a)" name searched)))

(define (raise-not-executable name path)
  (throw 'subprocess-not-executable
         (format #f "program ~a was found at ~a but is not executable" name path)))

;; ---------------------------------------------------------------------------
;; Resolution
;; ---------------------------------------------------------------------------

(define (search-path-of fields)
  "The declared search path. process.md: resolution is against an explicit path, not this
   process's PATH; the path arrives as part of the caller's environment."
  (let ((env (field fields 'environment)))
    (or (and env (assoc-ref env "PATH")) "")))

(define (resolve-program name fields)
  "Resolve NAME to an absolute path, or raise one of the two resolution errors."
  (define (check path searched)
    (cond ((not (file-exists? path)) (raise-not-found name searched))
          ((not (access? path X_OK)) (raise-not-executable name path))
          (else path)))
  (if (string-index name #\/)
      (check (if (absolute-file-name? name)
                 name
                 (string-append (or (field fields 'working-directory) ".") "/" name))
             name)
      (let ((searched (search-path-of fields)))
        (let loop ((dirs (if (string-null? searched) '() (string-split searched #\:))))
          (if (null? dirs)
              (raise-not-found name searched)
              (let ((candidate (string-append (car dirs) "/" name)))
                (if (and (file-exists? candidate) (access? candidate X_OK))
                    candidate
                    (loop (cdr dirs)))))))))

;; ---------------------------------------------------------------------------
;; The handle
;; ---------------------------------------------------------------------------

(define-record-type <handle>
  (make-handle port state status output truncated? limit)
  handle?
  (port      handle-port)
  (state     handle-state     set-handle-state!)
  (status    handle-status    set-handle-status!)
  (output    handle-output    set-handle-output!)
  (truncated? handle-truncated? set-handle-truncated?!)
  (limit     handle-limit))

(define default-capture-limit (* 1024 1024))

;; ---------------------------------------------------------------------------
;; Start
;; ---------------------------------------------------------------------------

(define (subprocess-start . fields)
  "Start a program. Returns a handle; a failure to start raises before any process exists."
  (let* ((name (field fields 'program))
         (args (or (field fields 'arguments) '()))
         (mode (or (field fields 'stdio) 'captured))
         (limit (or (field fields 'capture-limit) default-capture-limit))
         (path (resolve-program name fields))
         (previous (getcwd))
         (wd (or (field fields 'working-directory) previous)))
    (when (eq? mode 'inherited)
      (error "subprocess: inherited stdio is not implemented by this backend"))
    (dynamic-wind
      (lambda () (chdir wd))
      (lambda ()
        ;; Arguments are handed to the kernel as a vector: open-pipe* execs directly and
        ;; does not invoke a shell.
        (let ((port (apply open-pipe* OPEN_READ path args)))
          (make-handle port 'running #f "" #f limit)))
      (lambda () (chdir previous)))))

;; ---------------------------------------------------------------------------
;; Bounded capture
;; ---------------------------------------------------------------------------

(define (read-bounded port limit)
  "Read until the port closes, keeping at most LIMIT bytes.
   process.md: \"reaching it truncates the capture while the process keeps running\". So the
   port is drained after the limit is reached: a reader that stopped reading would leave the
   writer blocked on a full pipe, or killed by SIGPIPE, and the process would not have kept
   running at all."
  (let loop ((chunks '()) (kept 0) (truncated? #f))
    (let ((chunk (get-bytevector-some port)))
      (if (eof-object? chunk)
          (values (apply string-append (reverse chunks)) truncated?)
          (let* ((size (bytevector-length chunk))
                 (room (- limit kept)))
            (cond
             ((<= size room)
              (loop (cons (utf8->string chunk) chunks) (+ kept size) truncated?))
             (else
              ;; Drain the rest; keep only what fits.
              (let ((kept-bytes (make-bytevector (max room 0))))
                (when (> room 0) (bytevector-copy! chunk 0 kept-bytes 0 room))
                (loop (if (> room 0)
                          (cons (utf8->string kept-bytes) chunks)
                          chunks)
                      limit
                      #t)))))))))

;; ---------------------------------------------------------------------------
;; Waiting, and how the process ended
;; ---------------------------------------------------------------------------

;; close-pipe returns the raw wait status: an exit code sits in bits 8-15, a signal in the
;; low seven bits. process.md reports the first as a code and the second as a signal.
(define (decode-status raw output truncated?)
  (let* ((signal (logand raw #x7f))
         (code (logand (ash raw -8) #xff)))
    (list (cons 'exited? (zero? signal))
          (cons 'code (if (zero? signal) code #f))
          (cons 'signal (if (zero? signal) #f signal))
          (cons 'output output)
          (cons 'truncated? truncated?))))

(define (subprocess-wait handle)
  "Block until the process exits; return an alist describing how it ended.
   Waiting is idempotent: a second wait returns the same status."
  (if (eq? (handle-state handle) 'running)
      (let-values (((output truncated?) (read-bounded (handle-port handle) (handle-limit handle))))
        (let* ((raw (close-pipe (handle-port handle)))
               (status (decode-status raw output truncated?)))
          (set-handle-status! handle status)
          (set-handle-output! handle output)
          (set-handle-truncated?! handle truncated?)
          (set-handle-state! handle 'exited)
          status))
      (handle-status handle)))

(define (subprocess-exited? handle)
  (eq? (handle-state handle) 'exited))

(define (subprocess-status handle)
  "The status, or #f while running."
  (and (eq? (handle-state handle) 'exited) (handle-status handle)))

(define (subprocess-stop handle signal)
  "Ask the running process to stop. A pipe port started by open-pipe* does not expose the
   child's pid to Guile, so this reports that it could not signal rather than pretending the
   process stopped; a caller that needs a stoppable process waits on it instead."
  #f)

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-subprocess))
(define (component-version) "0.1.0")

(define (service-ref service key)
  "The operation KEY of SERVICE; one it does not carry is an error at the call site."
  (let ((p (assq key (cdr service))))
    (if p (cdr p) (error "eutopia-subprocess: the service has no" key))))

(define (subprocess-service)
  "What a consumer of this component may call."
  (list 'service
        (cons 'start subprocess-start)
        (cons 'wait subprocess-wait)
        (cons 'stop subprocess-stop)
        (cons 'exited? subprocess-exited?)
        (cons 'status subprocess-status)))

(define (subprocess-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-subprocess (subprocess-service)))

