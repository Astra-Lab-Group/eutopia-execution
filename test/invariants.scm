;;; The execution layer's contracts, as assertions.
;;;
;;; Every assertion below is written from a clause of one of the documents in docs/:
;;; process.md, confinement.md, permission.md, approval.md, jobs.md. Where an assertion
;;; and a document disagree, the document is right and the assertion is the bug.
;;;
;;; The suite is written before the implementation exists, which is the point: it states
;;; what a passing implementation must do, so "no implementation yet" is a visible failure
;;; rather than a silently skipped test.

(use-modules (srfi srfi-1)
             (srfi srfi-13)
             (ice-9 format)
             (ice-9 receive))

(define passed 0)
(define failed 0)

(define (ref alist key)
  (let ((p (assq key alist)))
    (and p (cdr p))))

(define-syntax check-that
  (syntax-rules ()
    ((_ description expr)
     (let ((result (catch #t
                     (lambda () expr)
                     (lambda (key . args) (cons 'raised (cons key args))))))
       (if (eq? result #t)
           (begin (format #t "ok   ~a~%" description) (set! passed (+ passed 1)))
           (begin (format #t "FAIL ~a~%     got: ~s~%" description result)
                  (set! failed (+ failed 1))))))))

;;; The keyword forms the contracts are written in. They are syntax, not functions: a
;;; contract's example is a form a reader can copy, and the assertion below copies it
;;; literally. Each expands to a keyword-value pair so a component can read the fields it
;;; was given by name rather than by position.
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
(define-syntax operation
  (syntax-rules () ((_ value) (list 'operation value))))
(define-syntax subject
  (syntax-rules () ((_ value) (list 'subject value))))
(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))
(define-syntax workspace
  (syntax-rules () ((_ value) (list 'workspace value))))
(define-syntax consequence
  (syntax-rules () ((_ value) (list 'consequence value))))
(define-syntax options
  (syntax-rules () ((_ value) (list 'options value))))
(define-syntax answerer
  (syntax-rules () ((_ value) (list 'answerer value))))
(define-syntax policy
  (syntax-rules () ((_ value) (list 'policy value))))
(define-syntax mode
  (syntax-rules () ((_ value) (list 'mode value))))
(define-syntax source
  (syntax-rules () ((_ name decide) (list 'source name decide))))
(define-syntax request
  (syntax-rules () ((_ value) (list 'request value))))
(define-syntax sources
  (syntax-rules () ((_ value) (list 'sources value))))
(define-syntax id
  (syntax-rules () ((_ value) (list 'id value))))
(define-syntax producer
  (syntax-rules () ((_ value) (list 'producer value))))

;; jobs.md: "The work learns it was cancelled through the handle it was given, and stops
;; when it reaches a point where stopping is safe." The test's work cooperates, because a
;; job whose work ignores the request is a different assertion (it keeps running).
(define (spinner)
  "Work that runs until its handle reports a cancellation request."
  (lambda (report)
    (let loop ((i 0))
      (if (report 'cancelled?)
          i
          (begin (report i) (loop (+ i 1)))))))

(define subprocess (resolve-module '(eutopia subprocess) #:ensure #f))
(define confinement (resolve-module '(eutopia confinement) #:ensure #f))
(define permission (resolve-module '(eutopia permission) #:ensure #f))
(define approval (resolve-module '(eutopia approval) #:ensure #f))
(define jobs (resolve-module '(eutopia jobs) #:ensure #f))

(define (have? mod name)
  (and mod (module-variable mod name) #t))

(define reported '())

(define (need component module names)
  "Fail once per component, naming every export it is missing."
  (let ((missing (filter (lambda (n) (not (have? module n))) names)))
    (if (null? missing)
        #t
        (begin
          (unless (memq component reported)
            (set! reported (cons component reported))
            (format #t "FAIL ~a is missing ~a~%" component
                    (string-join (map symbol->string missing) ", "))
            (set! failed (+ failed 1)))
          #f))))

(define (absent component module names)
  "True when MODULE provides none of NAMES; used by the assertions about what a component
   must not export, which must not be reported as a missing component."
  (and module (every (lambda (n) (not (have? module n))) names)))

;;; ===========================================================================
;;; process.md — starting a program
;;; ===========================================================================

(define test-environment
  (list (cons "PATH" (or (getenv "PATH") (error "test runner needs PATH")))))

(define (process-ready?)
  (need "eutopia-subprocess" subprocess
        '(subprocess-start subprocess-wait subprocess-stop subprocess-exited? subprocess-status)))

;; contract: "A start is a program, an argument vector, and an environment. No shell, no
;; string parsing, no globbing, no quoting rules." and "There is no shell-string entry point."
(check-that "a start names a program and an argument vector, and there is no shell-string entry point"
  (if (process-ready?)
      (and (not (have? subprocess 'run-command))
           (not (have? subprocess 'run-shell))
           (not (have? subprocess 'start-string)))
      #f))

;; contract §The handle: "Waiting is idempotent. A second wait on an exited process returns
;; the same status rather than an error."
(check-that "waiting twice returns the same status rather than an error"
  (if (process-ready?)
      (let* ((start (module-ref subprocess 'subprocess-start))
             (wait  (module-ref subprocess 'subprocess-wait))
             (h (start (program "true")
                       (arguments '())
                       (environment test-environment)
                       (working-directory "/tmp")
                       (stdio 'captured))))
        (let ((first (wait h)))
          (and (eqv? (ref first 'code) 0) (equal? first (wait h)))))
      #f))

;; contract §Exit: "A non-zero exit is not an error of this component. It is a result."
(check-that "a non-zero exit is a result carrying the program's status, not an exception"
  (if (process-ready?)
      (let* ((start (module-ref subprocess 'subprocess-start))
             (wait  (module-ref subprocess 'subprocess-wait))
             (h (start (program "false")
                       (arguments '())
                       (environment test-environment)
                       (working-directory "/tmp")
                       (stdio 'captured))))
        (eqv? (ref (wait h) 'code) 1))
      #f))

;; contract §Resolution: "Not found and not executable are separate errors."
(check-that "a program that does not exist fails before any process exists, naming the search path"
  (if (process-ready?)
      (let* ((start (module-ref subprocess 'subprocess-start))
             (outcome (catch #t
                        (lambda ()
                          (start (program "this-program-does-not-exist-eutopia")
                                 (arguments '())
                                 (environment test-environment)
                                 (working-directory "/tmp")
                                 (stdio 'captured)))
                        (lambda (key . args) (cons key args)))))
        ;; "Not found and not executable are separate errors" — so this must be not-found,
        ;; and it must carry the search path it used.
        (and (pair? outcome)
             (eq? (car outcome) 'subprocess-not-found)
             (string? (cadr outcome))
             (and (string-contains (cadr outcome) (assoc-ref test-environment "PATH")) #t)))
      #f))

;; contract §Output: "Capture is bounded ... reaching it truncates the capture while the
;; process keeps running" and "Truncation is reported."
(check-that "output beyond the captured bound is truncated, and the truncation is reported"
  (if (process-ready?)
      (let* ((start (module-ref subprocess 'subprocess-start))
             (wait  (module-ref subprocess 'subprocess-wait))
             (h (start (program "sh")
                       (arguments '("-c" "i=0; while [ $i -lt 6000 ]; do echo eutopia; i=$((i+1)); done"))
                       (environment test-environment)
                       (working-directory "/tmp")
                       (stdio 'captured)
                       (capture-limit 4096)))
             (r (wait h)))
        (and (eqv? (ref r 'code) 0)
             (eq? (ref r 'truncated?) #t)
             (<= (string-length (ref r 'output)) 4096)))
      #f))

;;; ===========================================================================
;;; confinement.md — the constraints a process runs under
;;; ===========================================================================

(define (confinement-ready?)
  (need "confinement" confinement
        '(sandbox-start sandbox-capabilities)))

(define (sandbox-policy-ready?)
  (need "eutopia-sandbox-policy" confinement
        '(sandbox-policy-resolve sandbox-path-inside? sandbox-policy-mode-of sandbox-mode-set!)))

;; contract §Membership: the five rows of the table. The root is a real directory, because
;; the test is about canonical forms and a path that does not exist has none.
(define workspace-root
  (let ((d (string-append (or (getenv "TMPDIR") "/tmp") "/eutopia-invariants-ws")))
    (system* "mkdir" "-p" (string-append d "/src"))
    (call-with-output-file (string-append d "/src/main.scm") (lambda (p) (display "" p)))
    d))

(check-that "membership is decided on the canonical form: a sibling sharing a prefix is outside"
  (if (sandbox-policy-ready?)
      (let ((inside? (module-ref confinement 'sandbox-path-inside?)))
        (and (inside? (string-append workspace-root "/src/main.scm") workspace-root)
             (inside? workspace-root workspace-root)
             (not (inside? (string-append workspace-root "-old/file") workspace-root))
             (not (inside? (string-append workspace-root "/../secrets") workspace-root))))
      #f))

;; contract §What a resolution contains: "The default is workspace-write, host, isolated."
(check-that "a resolution with no override is workspace-write, host, isolated processes"
  (if (sandbox-policy-ready?)
      (let* ((resolve (module-ref confinement 'sandbox-policy-resolve))
             (p (resolve (session 'test-session) (workspace workspace-root))))
        (and (eq? (ref p 'mode) 'workspace-write)
             (eq? (ref p 'network) 'host)
             (eq? (ref p 'process) 'isolated)))
      #f))

;; contract §What a resolution contains: a deployment that wants no network says so.
(check-that "a resolution can ask for no network"
  (if (sandbox-policy-ready?)
      (let* ((resolve (module-ref confinement 'sandbox-policy-resolve))
             (p (resolve (session 'test-session) (workspace workspace-root) (list 'network 'none))))
        (eq? (ref p 'network) 'none))
      #f))

;; confinement.md §Modes: read-only grants no writable path; danger-full-access is no
;; confinement at all.
(check-that "read-only grants no writable path and danger-full-access is unconfined"
  (if (sandbox-policy-ready?)
      (let* ((resolve (module-ref confinement 'sandbox-policy-resolve))
             (ro (resolve (session 'test-session) (workspace workspace-root)
                          (mode 'read-only)))
             (danger (resolve (session 'test-session) (workspace workspace-root)
                              (mode 'danger-full-access))))
        (and (eq? (ref ro 'mode) 'read-only)
             (null? (ref (ref ro 'filesystem) 'writable))
             (eq? (ref danger 'process) 'shared)))
      #f))

;; confinement.md §Modes: a typo in the mode is refused rather than treated as the default.
(check-that "an unknown mode is refused, not silently treated as the default"
  (if (sandbox-policy-ready?)
      (let* ((resolve (module-ref confinement 'sandbox-policy-resolve))
             (outcome (catch #t
                        (lambda ()
                          (resolve (session 'test-session) (workspace workspace-root)
                                   (mode 'workspace-write-all)))
                        (lambda (key . args) (cons key args)))))
        (and (pair? outcome) (eq? (car outcome) 'policy-invalid-mode)))
      #f))

;; confinement.md §The session carries its mode: the switch is a log-only entry, the last one
;; wins, and a session without one runs under the default.
(check-that "a session's mode switch is the last entry it carries, and survives a reload"
  (if (sandbox-policy-ready?)
      (let* ((mode-of (module-ref confinement 'sandbox-policy-mode-of))
             (set-mode! (module-ref confinement 'sandbox-mode-set!))
             (open (module-ref (resolve-module '(eutopia session)) 'session-open))
             (rec (open (id "mode-test") (producer 'user))))
        (and (eq? (mode-of rec 'workspace-write) 'workspace-write)
             (eq? (set-mode! rec 'read-only) 'read-only)
             (eq? (mode-of rec 'workspace-write) 'read-only)
             (eq? (set-mode! rec 'danger-full-access) 'danger-full-access)
             (eq? (mode-of rec 'workspace-write) 'danger-full-access)
             ;; the entry is log-only: a mode switch is not a message the model reads.
             (let ((session-mod (resolve-module '(eutopia session))))
               (eq? ((module-ref session-mod 'entry-kind-of)
                     (car (reverse ((module-ref session-mod 'record-entries-of) rec))))
                    'sandbox-mode))))
      #f))

;; contract §What a resolution contains: "Unresolved is not a fallback ... the answer is an
;; error, not the default."
(check-that "a policy that cannot be resolved is an error, not the default"
  (if (sandbox-policy-ready?)
      (let* ((resolve (module-ref confinement 'sandbox-policy-resolve))
             (outcome (catch #t
                        (lambda () (resolve (session 'no-such-session) (workspace "/nope")))
                        (lambda (key . args) (cons key args)))))
        ;; The refusal names the resolution, not an arbitrary later failure.
        (and (pair? outcome)
             (eq? (car outcome) 'policy-unresolved)))
      #f))

;; contract §Enforcement: "An error establishing a constraint prevents the start ... This is
;; the one place where 'failed to be confined' and 'not confined' must not be the same
;; outcome."
(check-that "a constraint the backend cannot establish prevents the start rather than running unconfined"
  (if (confinement-ready?)
      (let* ((caps (module-ref confinement 'sandbox-capabilities))
             (start (module-ref confinement 'sandbox-start))
             (offered (caps))
             ;; `resources` is the class this backend does not claim; a policy asking for it
             ;; must be refused rather than started without it.
             (policy-value `((filesystem (root . ,workspace-root)
                                         (read-only ("/usr")) (writable (,workspace-root)))
                             (network . none)
                             (process . isolated)
                             (resources ((memory . "2GiB")))))
             (outcome (catch #t
                        (lambda ()
                          (start (program "true")
                                 (arguments '())
                                 (environment test-environment)
                                 (working-directory workspace-root)
                                 (policy policy-value)))
                        (lambda (key . args) (cons key args)))))
        ;; Refused, because this backend does not claim `resources` — and the refusal names
        ;; the class rather than failing somewhere later.
        (and (not (memq 'resources offered))
             (pair? outcome)
             (eq? (car outcome) 'constraint-unavailable)))
      #f))

;;; ===========================================================================
;;; permission.md — the decision before the start
;;; ===========================================================================

(define (permission-ready?)
  (need "eutopia-permission" permission
        '(permission-decide allowed? refused? refusal-rule)))

;; contract: "The answer is a value, not an exception."
(check-that "a refusal is a returned value, not a raised exception"
  (if (permission-ready?)
      (let ((decide (module-ref permission 'permission-decide)))
        (catch #t
          (lambda ()
            (let ((d (decide (operation 'write-file)
                             (subject "/etc/passwd")
                             (session 'test-session))))
              (not (eq? d #f))))
          (lambda (key . args) #f)))
      #f))

;; contract: "A refusal carries a reason that names the rule."
(check-that "a refusal names the rule it broke"
  (if (permission-ready?)
      (let* ((decide (module-ref permission 'permission-decide))
             (refused? (module-ref permission 'refused?))
             (rule (module-ref permission 'refusal-rule))
             (d (decide (operation 'write-file)
                        (subject "/etc/passwd")
                        (session 'test-session))))
        (and (refused? d) (symbol? (rule d))))
      #f))

;; contract §Defaults: "No policy means no permission. A component whose configuration names
;; no policy refuses every operation it is asked about."
(check-that "a component with no policy refuses every operation it is asked about"
  (if (permission-ready?)
      (let* ((decide (module-ref permission 'permission-decide))
             (refused? (module-ref permission 'refused?)))
        (and (refused? (decide (operation 'write-file) (subject "/tmp/x") (session 'no-policy)))
             (refused? (decide (operation 'run-command) (subject "/usr/bin/true") (session 'no-policy)))))
      #f))

;;; ===========================================================================
;;; approval.md — asking a human
;;; ===========================================================================

(define (approval-ready?)
  (need "eutopia-approval" approval
        '(approval-request approval-await allow-once? allow-always? refused?)))

;; contract §An approval is a request: "names the operation, what it will do, and what the
;; answer allows."
(check-that "a request carries the operation, its consequence and the answers available"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (r (request (operation 'run-command)
                         (consequence "Delete 412 files")
                         (options '(allow-once allow-always refuse)))))
        (and (eq? (ref r 'operation) 'run-command)
             (string? (ref r 'consequence))
             (equal? (ref r 'options) '(allow-once allow-always refuse))))
      #f))

;; contract §When nobody answers: "If no surface is attached — a headless run, a disconnected
;; client, a timeout — the operation is refused."
(check-that "no answerer means refusal, distinguishable from a human's refusal"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (await (module-ref approval 'approval-await))
             (refused? (module-ref approval 'refused?))
             (missing? (module-ref approval 'refused-for-absence?))
             (r (request (operation 'run-command)
                         (consequence "Delete 412 files")
                         (options '(allow-once allow-always refuse))))
             (answer (await r (answerer #f))))
        (and (refused? answer) (missing? answer)))
      #f))

;;; approval.md §The chain: allow, deny, ask; an abstention passes to the next source; an
;;; exhausted chain denies; the harness never invents an outcome.
(check-that "a source's allow settles the chain, and an abstention passes to the next source"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (chain (module-ref approval 'approval-chain))
             (make-decision (module-ref approval 'make-decision))
             (allow? (module-ref approval 'allow?))
             (deny? (module-ref approval 'deny?))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (sources (list (list 'source 'rules (lambda (req) (make-decision 'ask "not mine")))
                            (list 'source 'llm (lambda (req) (make-decision 'allow "safe")))))
             (outcome (chain r sources)))
        (and (allow? (car outcome))
             (eq? (cdr outcome) 'llm)))
      #f))

;; approval.md §The chain: "an exhausted chain denies — uncertainty is never permission."
(check-that "a source that throws abstains and an exhausted chain asks a human"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (chain (module-ref approval 'approval-chain))
             (abstain? (module-ref approval 'abstain?))
             (deny? (module-ref approval 'deny?))
             (make-decision (module-ref approval 'make-decision))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (flaky (list 'source 'rules (lambda (req) (error "boom"))))
             (outcome (chain r (list flaky))))
        ;; the thrower abstains; the exhausted chain abstains so the caller can ask a human,
        ;; and a caller with no answerer gets a denial from approval-decide.
        (and (abstain? (car outcome))
             (eq? (cdr outcome) 'exhausted)
             (deny? ((module-ref approval 'approval-decide)
                     (list 'request r) (list 'sources (list flaky))))))
      #f))

;; approval.md §An approval is a request, not a question: a decision from a source does not
;; run anything; an allow-once from a human settles one operation.
(check-that "a human answers a chain that abstained, and no answerer denies"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (decide (module-ref approval 'approval-decide))
             (make-decision (module-ref approval 'make-decision))
             (allow? (module-ref approval 'allow?))
             (deny? (module-ref approval 'deny?))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (abstain (list 'source 'rules (lambda (req) (make-decision 'ask "not mine")))))
        (and (allow? (decide (list 'request r)
                             (list 'answerer (lambda (req) 'allow-once))
                             (list 'sources (list abstain))))
             (deny? (decide (list 'request r)
                            (list 'sources (list abstain))))
             (deny? (decide (list 'request r)
                            (list 'answerer (lambda (req) 'refuse))
                            (list 'sources (list abstain))))))
      #f))

;;; ===========================================================================
;;; approval.md §Presets: a preset is a named configuration of the chain. The `smart` presets
;;; differ by who is asked, not by how many; `yolo` and `manual` run no chain at all.
(check-that "each preset names the chain it runs, and the smart ones differ by who is asked"
  (if (approval-ready?)
      (let* ((presets (module-ref approval 'approval-presets))
             (field (lambda (name key)
                      (let ((p (presets name)))
                        (and (pair? p)
                             (assq key (cdr p))
                             (cdr (assq key (cdr p))))))))
        (and (every (lambda (n)
                      (and (presets n) (assq 'chain (cdr (presets n)))))
                    '(manual strict smart-rules smart-llm smart-jev yolo))
             (equal? (field 'smart-rules 'chain) '(rules))
             (equal? (field 'smart-llm 'chain) '(llm))
             (equal? (field 'smart-jev 'chain) '(jev))
             (not (equal? (field 'smart-rules 'chain)
                          (field 'smart-llm 'chain)))
             (not (equal? (field 'smart-llm 'chain)
                          (field 'smart-jev 'chain)))
             (equal? (field 'yolo 'chain) '())
             (equal? (field 'manual 'chain) '())))
      #f))

;; approval.md §Presets: `strict` restricts the rules source to refusing or escalating — that
;; restriction belongs to the preset, not to the source.
(check-that "the strict preset's rules source may not permit"
  (if (approval-ready?)
      (let* ((presets (module-ref approval 'approval-presets))
             (p (presets 'strict))
             (fields (and (pair? p) (cdr p)))
             (field (lambda (key)
                      (and fields (assq key fields) (cdr (assq key fields))))))
        (and (equal? (field 'chain) '(rules))
             (equal? (field 'restrict) '(deny ask))))
      #f))

;; approval.md §Presets: a preset is selected by configuration, not by a caller at request
;; time — a request carries no mode of its own.
(check-that "a preset is named by the deployment, not carried on a request"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x"))))
        (and (not (assq 'mode (cdr r)))
             (not (assq 'preset (cdr r)))))
      #f))

;; approval.md §Presets: the strict preset's restriction is enforced by the chain, not just
;; written down — a rules source that answers `allow` under strict does not permit.
(check-that "the strict preset's restriction is enforced by the chain, not just written down"
  (if (approval-ready?)
      (let* ((chain (module-ref approval 'approval-chain))
             (request (module-ref approval 'approval-request))
             (abstain? (module-ref approval 'abstain?))
             (allow? (module-ref approval 'allow?))
             (make-decision (module-ref approval 'make-decision))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (decide (lambda (_) (make-decision 'allow "the rules say yes")))
             (sources (list (list 'source 'rules decide)))
             ;; under strict, `allow` is not among the answer kinds the source may give
             (outcome (chain r sources '(deny ask))))
        (and ;; the source's allow was not taken as the decision: the chain abstained
             (abstain? (car outcome))
             (eq? (cdr outcome) 'exhausted)
             ;; and with no restriction, the same source does permit
             (allow? (car (chain r sources)))))
      #f))

;;; jobs.md — work that outlives one call
;;; ===========================================================================

(define (jobs-ready?)
  (need "eutopia-jobs" jobs '(jobs-submit jobs-query jobs-cancel jobs-collect jobs-list)))

;; contract: "Querying is not waiting. jobs-query answers with the state as it stands now."
(check-that "querying a running job returns its state without blocking"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (query  (module-ref jobs 'jobs-query))
             (cancel (module-ref jobs 'jobs-cancel))
             (id (submit (spinner) "spin")))
        (let ((state (query id)))
          (cancel id)
          (and state (not (eq? state 'finished)))))
      #f))

;; contract §What a finished job reports: "A cancelled job is not a failed job."
(check-that "a cancelled job reports cancelled, which is distinguishable from failed"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (cancel (module-ref jobs 'jobs-cancel))
             (collect (module-ref jobs 'jobs-collect))
             (cancelled? (module-ref jobs 'job-cancelled?))
             (failed? (module-ref jobs 'job-failed?))
             (id (submit (spinner) "forever")))
        (cancel id)
        (let ((result (collect id)))
          (and (cancelled? result) (not (failed? result)))))
      #f))

;; contract: "Collecting a finished job is idempotent."
(check-that "collecting twice returns the same result rather than an error"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (collect (module-ref jobs 'jobs-collect))
             (id (submit (lambda (report) 42) "quick")))
        (equal? (collect id) (collect id)))
      #f))

;;; ===========================================================================
;;; jobs.md §Listing: a job has an owner, and the owner is a session
;;; ===========================================================================

;; contract: "jobs-list answers the jobs one session owns, newest first."
(check-that "jobs-list answers the session's jobs, newest first, and nobody else's"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (list-jobs (module-ref jobs 'jobs-list))
             (first (submit (lambda (report) 1) "first job" "s-1"))
             (second (submit (lambda (report) 2) "second job" "s-1"))
             (other (submit (lambda (report) 3) "another session's job" "s-2"))
             (unowned (submit (lambda (report) 4) "nobody's job"))
             (rows (list-jobs "s-1")))
        (and ;; two jobs belong to s-1, newest first
             (= (length rows) 2)
             (equal? (map (lambda (r) (cdr (assq 'id r))) rows) (list second first))
             ;; the label travels with the row
             (equal? (cdr (assq 'label (car rows))) "second job")
             ;; another session's job is not in this session's list
             (not (memq other (map (lambda (r) (cdr (assq 'id r))) rows)))
             ;; and an unowned job is listed by nobody
             (not (memq unowned (map (lambda (r) (cdr (assq 'id r))) rows)))
             (null? (list-jobs "s-3"))))
      #f))

;; contract: "A job that has finished stays in the list while its record is held."
(check-that "a finished job stays in the list, with its outcome"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (collect (module-ref jobs 'jobs-collect))
             (list-jobs (module-ref jobs 'jobs-list))
             (id (submit (lambda (report) 'done) "finished job" "s-list"))
             (rows (begin (collect id) (list-jobs "s-list"))))
        (and (= (length rows) 1)
             (equal? (cdr (assq 'id (car rows))) id)
             (equal? (cdr (assq 'state (car rows))) 'finished)
             (equal? (cdr (assq 'outcome (car rows))) 'returned)))
      #f))

;; contract: "A job submitted without a session has no owner and is listed by nobody."
(check-that "a job submitted without a session has no owner"
  (if (jobs-ready?)
      (let* ((submit (module-ref jobs 'jobs-submit))
             (list-jobs (module-ref jobs 'jobs-list))
             (unowned (submit (lambda (report) 1) "no session")))
        (and (null? (list-jobs "s-any"))
             (null? (list-jobs #f))
             (not (member unowned
                          (map (lambda (r) (cdr (assq 'id r))) (list-jobs "s-any"))))))
      #f))

;;; ===========================================================================
;;; ---------------------------------------------------------------------------
;;; The component contract, checked for every component this repository ships.
;;;
;;; assembly.md §What a component is: a module exports what it provides, the version it is,
;;; its effect body and its service, plus the reader a consumer uses. An operation reached
;;; by calling the module is a second interface.
;;; ---------------------------------------------------------------------------

(define (module-export-list name)
  "The names the module called NAME exports."
  (let ((iface (resolve-interface name)) (out '()))
    (module-for-each (lambda (sym var) (set! out (cons sym out))) iface)
    out))

;; assembly.md §What a component is: the effect body is named after the component, so
;; `eutopia-sandbox` is `sandbox-effect-body` even though its module is `(eutopia confinement)`.
(define (component-local name)
  (let* ((parts (string-split (symbol->string name) #\-))
         (local (if (and (pair? parts) (string=? (car parts) "eutopia"))
                    (cdr parts)
                    parts)))
    (string-join local "-")))

(define (component-body-name name)
  (string->symbol (string-append (component-local name) "-effect-body")))

(define (component-contract-holds? module)
  (let* ((iface (module-export-list module))
         (provides (let ((v (module-variable (resolve-interface module) 'component-provides)))
                     (and v (variable-bound? v) ((variable-ref v))))))
    (and (if (memq 'component-provides iface) #t #f)
         (if (memq 'component-version iface) #t #f)
         (and (list? provides)
              (pair? provides)
              (every (lambda (name) (if (memq (component-body-name name) iface) #t #f))
                     provides)))))

(check-that "eutopia-subprocess exports the component contract"
  (component-contract-holds? '(eutopia subprocess)))

(check-that "eutopia-sandbox exports the component contract"
  (component-contract-holds? '(eutopia confinement)))

(check-that "eutopia-permission exports the component contract"
  (component-contract-holds? '(eutopia permission)))

(check-that "eutopia-jobs exports the component contract"
  (component-contract-holds? '(eutopia jobs)))

;; isolation.md §Platform differences: "the profile generator is asserted while enforcement is
;; not". These are the generators for the two hosts this machine is not.
(define *test-policy*
  '((mode workspace-write)
    (filesystem ((root "/") (writable ("/work"))))
    (network none)
    (process ((memory-bytes 1048576) (pids 64)))))

(check-that "the seatbelt profile denies the network and writes only where the policy says"
  (let ((profile ((module-ref confinement 'seatbelt-profile) *test-policy*)))
    (and (string-contains profile "(deny network*)")
         (string-contains profile "/work")
         (not (string-contains profile "(allow file-write* (subpath \"/\"))")))))

(check-that "the windows helper receives the ceilings the policy asks for"
  (let ((args ((module-ref confinement 'windows-arguments) *test-policy*)))
    (and (member "--job-memory-bytes=1048576" args)
         (member "--active-processes=64" args)
         #t)))

(check-that "the backend this host offers is the one whose mechanism is present"
  (equal? ((module-ref confinement 'sandbox-backend)) 'linux))

;; approval.md §What an answer means: "`allow-always` is recorded where the deployment can find
;; it. A grant nobody can list is a grant nobody can revoke." A grant is scoped to an
;; operation class and to the session unless the deployment says otherwise.
(check-that "an allow-always grant is recorded, listed, and can be revoked"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (decide (module-ref approval 'approval-decide))
             (make-grants (module-ref approval 'make-grants))
             (grants-of (module-ref approval 'grants-of))
             (revoke! (module-ref approval 'revoke!))
             (granted? (module-ref approval 'granted?))
             (allow? (module-ref approval 'allow?))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (g (make-grants)))
        (and (allow? (decide (list 'request r)
                             (list 'answerer (lambda (req) 'allow-always))
                             (list 'grants g)
                             (list 'session 's1)))
             (granted? g 's1 'run-command)
             (equal? (grants-of g) (list (cons 's1 'run-command)))
             ;; granted: a second decide allows without asking
             (allow? (decide (list 'request r) (list 'grants g) (list 'session 's1)))
             ;; revoked: it asks again, and nobody answering is a denial
             (begin (revoke! g 's1 'run-command)
                    (not (granted? g 's1 'run-command)))))
      #f))

(check-that "a grant is scoped to its operation class, not to everything"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (decide (module-ref approval 'approval-decide))
             (make-grants (module-ref approval 'make-grants))
             (granted? (module-ref approval 'granted?))
             (deny? (module-ref approval 'deny?))
             (r (request (operation 'run-command) (consequence "rm -rf /tmp/x")))
             (other (request (operation 'write-file) (consequence "write /x")))
             (g (make-grants)))
        (decide (list 'request r) (list 'answerer (lambda (req) 'allow-always))
                (list 'grants g) (list 'session 's1))
        (and (granted? g 's1 'run-command)
             (not (granted? g 's1 'write-file))
             ;; a different session is not granted either
             (not (granted? g 's2 'run-command))
             ;; an ungranted operation asks and nobody answering denies
             (deny? (decide (list 'request other) (list 'grants g) (list 'session 's1)))))
      #f))

;; approval.md §What an answer means: "A machine grant is recorded under the deployment's
;; home and applies across sessions until it is revoked." The scope is the `scope` field of
;; the component's config, and the file is `machine-approvals.scm` under that home.
(check-that "a machine-scoped allow-always is recorded under the home and read back by a new load"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (service (module-ref approval 'approval-service))
             (allow? (module-ref approval 'allow?))
             (home (string-append (or (getenv "TMPDIR") "/tmp")
                                  "/eutopia-approval-machine-"
                                  (number->string (random 1000000))))
             (r (request (operation 'run-command) (consequence "run it")))
             (cfg (list (cons 'scope 'machine) (cons 'home home)))
             (first (service cfg)))
        (and (allow? ((assoc-ref first 'decide) (list 'request r) (list 'session 's1)
                      (list 'answerer (lambda (req) 'allow-always))))
             ;; the file exists under the home the config named
             (file-exists? (string-append home "/machine-approvals.scm"))
             ;; a fresh load (another process would see the same file) allows without asking
             (allow? ((assoc-ref (service cfg) 'decide)
                      (list 'request r) (list 'session 's2)))
             ;; a session-scoped service does NOT see it: the scope decides where it lives
             (not (allow? ((assoc-ref (service (list (cons 'scope 'session)
                                                    (cons 'home home)))
                                      'decide)
                           (list 'request r) (list 'session 's1))))))
      #f))

;; approval.md §What an answer means: "A grant written to disk is written whole, and a
;; revocation reaches the disk too." A grant removed from memory but left on disk comes back
;; on the next load — so the revocation must be visible in the file itself.
(check-that "revoking a machine grant reaches the file as well as memory"
  (if (approval-ready?)
      (let* ((request (module-ref approval 'approval-request))
             (service (module-ref approval 'approval-service))
             (allow? (module-ref approval 'allow?))
             (home (string-append (or (getenv "TMPDIR") "/tmp")
                                  "/eutopia-approval-revoke-"
                                  (number->string (random 1000000))))
             (file (string-append home "/machine-approvals.scm"))
             (cfg (list (cons 'scope 'machine) (cons 'home home)))
             (svc (service cfg))
             (r (request (operation 'run-command) (consequence "run it"))))
        (and (allow? ((assoc-ref svc 'decide) (list 'request r) (list 'session 's1)
                      (list 'answerer (lambda (req) 'allow-always))))
             ;; the grant reached the disk
             (file-exists? file)
             (begin ((assoc-ref svc 'revoke!) 's1 'run-command) #t)
             ;; the next decide asks again (no answerer → denied)
             (not (allow? ((assoc-ref svc 'decide) (list 'request r) (list 'session 's1))))
             ;; and a fresh load agrees: the revocation was written, not just forgotten
             (not (allow? ((assoc-ref (service cfg) 'decide)
                           (list 'request r) (list 'session 's1))))))
      #f))



;;; ===========================================================================
;;; approval.md §Presets — the sources the presets name
;;; ===========================================================================
;;;
;;; approval.md: "A source is a value, not a component. Which rule catalogue or model decides
;;; is the deployment's configuration; a provider is a value of `config`." Each preset names a
;;; source that must actually decide: `rules`, `llm`, `jev`.

(define approval-sources (resolve-module '(eutopia approval-sources) #:ensure #f))

(define (sources-ready?)
  (need "eutopia-approval-sources" approval-sources
        '(rules-source llm-source jev-source)))

(define (asked? d) (and ((module-ref approval 'abstain?) d) #t))
(define (refused? d) (and ((module-ref approval 'deny?) d) #t))
(define (permitted? d) (and ((module-ref approval 'allow?) d) #t))

;; the keyword forms are syntax in this file, so the helper builds the pairs directly rather
;; than calling the macros by a name a parameter would shadow
(define (an-approval-request op text)
  ((module-ref approval 'approval-request)
   (list 'operation op) (list 'consequence text)))

;; contract §Presets: `strict` — "A rule catalogue may refuse or escalate; it may not permit."
;; The restriction belongs to the preset, not the source: the chain enforces it.
(check-that "strict: a rules source that permits is held to deny or ask by the preset's restriction"
  (if (sources-ready?)
      (let* ((rule (list 'rule (list 'operation 'run-command) (list 'answer 'allow)))
             (src ((module-ref approval-sources 'rules-source) (list rule)))
             (request (an-approval-request 'run-command "run rm -rf /"))
             (outcome ((module-ref approval 'approval-chain) request (list src) '(deny ask))))
        ;; the source answered allow, which the restriction forbids, so the chain abstains
        (asked? (car outcome)))
      #f))

;; contract §Presets: `smart-rules` — "The rule catalogue decides alone."
(check-that "smart-rules: a rule that denies refuses the operation"
  (if (sources-ready?)
      (let* ((rule (list 'rule (list 'operation 'run-command)
                         (list 'consequence-has "rm -rf") (list 'answer 'deny)))
             (src ((module-ref approval-sources 'rules-source) (list rule)))
             (request (an-approval-request 'run-command "run rm -rf /"))
             (outcome ((module-ref approval 'approval-chain) request (list src))))
        (refused? (car outcome)))
      #f))

;; contract §A decision is a chain: a source that has no rule for the request abstains rather
;; than allowing.
(check-that "a rule catalogue with no rule for the operation abstains, and does not allow"
  (if (sources-ready?)
      (let* ((rule (list 'rule (list 'operation 'write-file) (list 'answer 'deny)))
             (src ((module-ref approval-sources 'rules-source) (list rule)))
             (request (an-approval-request 'run-command "run ls"))
             (outcome ((module-ref approval 'approval-chain) request (list src))))
        (asked? (car outcome)))
      #f))

;; contract §A decision is a chain: "The harness owns the options and re-checks every answer's
;; shape. A model cannot invent a decision the harness did not offer."
(check-that "llm: a model that answers outside the three abstains rather than permitting"
  (if (sources-ready?)
      (let* ((src ((module-ref approval-sources 'llm-source) (lambda (prompt) "maybe")))
             (request (an-approval-request 'run-command "run ls"))
             (outcome ((module-ref approval 'approval-chain) request (list src))))
        (asked? (car outcome)))
      #f))

(check-that "llm: a model that answers one of the three decides"
  (if (sources-ready?)
      (let* ((src ((module-ref approval-sources 'llm-source) (lambda (prompt) "deny")))
             (request (an-approval-request 'run-command "run ls"))
             (outcome ((module-ref approval 'approval-chain) request (list src))))
        (refused? (car outcome)))
      #f))

;; contract §Presets: `smart-jev` — "A bounded decision model decides alone." The bounds are
;; the deployment's: a judgement between them abstains rather than deciding.
(check-that "jev: a judgement between the bounds abstains, and one at the ceiling allows"
  (if (sources-ready?)
      (let* ((request (an-approval-request 'run-command "run ls"))
             (mid ((module-ref approval-sources 'jev-source) (lambda (r) 0.5)
                   #:ceiling 0.8 #:floor 0.2))
             (high ((module-ref approval-sources 'jev-source) (lambda (r) 0.9)
                    #:ceiling 0.8 #:floor 0.2))
             (chain (module-ref approval 'approval-chain)))
        (and (asked? (car (chain request (list mid))))
             (permitted? (car (chain request (list high))))))
      #f))

;; contract §A decision is a chain: a judgement outside [0,1] is not a judgement.
(check-that "jev: a judgement outside [0,1] abstains rather than allowing"
  (if (sources-ready?)
      (let* ((request (an-approval-request 'run-command "run ls"))
             (wild ((module-ref approval-sources 'jev-source) (lambda (r) 42.0)))
             (outcome ((module-ref approval 'approval-chain) request (list wild))))
        (asked? (car outcome)))
      #f))

(format #t "~%passed: ~a  failed: ~a~%" passed failed)
(exit (if (zero? failed) 0 1))
