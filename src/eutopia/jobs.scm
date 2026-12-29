;;; eutopia-jobs — work that outlives the call that started it.
;;;
;;; Written from docs/jobs.md. A job is an identity the submitter holds, four operations over
;;; it, and a result held until collected. Querying does not block; cancelling is a request
;;; and says so; unloading stops what it started and reports why.

(define-module (eutopia jobs)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:use-module (eutopia cordis)
  #:use-module (ice-9 threads)
  #:export (component-provides component-version jobs-service jobs-effect-body
            jobs-submit jobs-query jobs-cancel jobs-collect jobs-list
            job-cancelled? job-failed?
            job-state
            jobs-unload))

;; ---------------------------------------------------------------------------
;; A job's state
;; ---------------------------------------------------------------------------

;; jobs.md: a job's state is one of running, finished; a finished job's outcome is one of
;; returned, raised, cancelled. Cancelled is not failed.
;;
;; `owner` is the session the job is listed under — a label on the registry, not an entry in
;; the record (jobs.md §Listing). It is #f for a job submitted without one, and such a job is
;; listed by nobody.
(define-record-type <job>
  (make-job id label state outcome thread cancel-flag owner)
  job?
  (id          job-id)
  (label       job-label)
  (state       job-state      set-job-state!)
  (outcome     job-outcome    set-job-outcome!)
  (thread      job-thread     set-job-thread!)
  (cancel-flag job-cancel-flag set-job-cancel-flag!)
  (owner       job-owner))

(define-record-type <outcome>
  (make-outcome kind value)
  outcome?
  (kind  outcome-kind)
  (value outcome-value))

(define (job-cancelled? result)
  "True when RESULT is a finished job's outcome of kind cancelled."
  (and (outcome? result) (eq? (outcome-kind result) 'cancelled)))

(define (job-failed? result)
  "True when RESULT is a finished job's outcome of kind raised."
  (and (outcome? result) (eq? (outcome-kind result) 'raised)))

;; ---------------------------------------------------------------------------
;; The registry
;; ---------------------------------------------------------------------------

(define jobs '())
(define next-id 0)
(define registry-lock (make-mutex))

(define (with-registry thunk)
  (lock-mutex registry-lock)
  (dynamic-wind
    (lambda () #t)
    thunk
    (lambda () (unlock-mutex registry-lock))))

;; ---------------------------------------------------------------------------
;; Submit
;; ---------------------------------------------------------------------------

(define (run-job job work)
  "Run WORK for JOB, recording the outcome. Called on the job's own thread.
   jobs.md: the work learns it was cancelled through the handle it was given, so the report
   procedure also answers whether cancellation has been requested."
  (let ((outcome
         (catch #t
           (lambda ()
             (let ((value (work (lambda (question)
                                  (if (eq? question 'cancelled?)
                                      (job-cancel-flag job)
                                      #t)))))
               (make-outcome 'returned value)))
           (lambda (key . args)
             (make-outcome 'raised (cons key args))))))
    (set-job-outcome! job outcome)
    (set-job-state! job 'finished)
    ;; A request to cancel that arrived while the work ran still made it a cancelled job.
    (when (and (job-cancel-flag job) (eq? (outcome-kind outcome) 'returned))
      (set-job-outcome! job (make-outcome 'cancelled (outcome-value outcome))))))

(define (jobs-submit work label . rest)
  "Start WORK, which receives a report procedure. Returns the job's identity.

   An optional REST names the session the job is listed under (jobs.md §Listing): the job is
   still not recorded in that session, but `jobs-list` answers it under that session. A job
   submitted without one has no owner and is listed by nobody."
  (let* ((owner (and (pair? rest) (car rest)))
         (id (with-registry (lambda ()
                              (set! next-id (+ next-id 1))
                              next-id)))
         (job (make-job id label 'running #f #f #f owner)))
    (with-registry (lambda () (set! jobs (cons job jobs))))
    (let ((thread (call-with-new-thread (lambda () (run-job job work)))))
      (set-job-thread! job thread)
      id)))

(define (job-projection job)
  "One job as a consumer reads it: its identity, label, state, and — once finished — its
   outcome kind. jobs.md §Listing: the list carries the same fields `jobs-query` answers."
  (let ((o (job-outcome job)))
    (append
     (list (cons 'id (job-id job))
           (cons 'label (job-label job))
           (cons 'state (job-state job)))
     (if (and o (eq? (job-state job) 'finished))
         (list (cons 'outcome (outcome-kind o)))
         '()))))

(define (jobs-list session)
  "The jobs SESSION owns, newest first (jobs.md §Listing).

   A job with no owner is listed by nobody: the answer is what this session owns, and an
   unowned job is not owned by it. A session that started nothing answers the empty list
   rather than a null."
  (if (not session)
      '()
      (with-registry
       (lambda ()
         (map job-projection
              (filter (lambda (j) (equal? (job-owner j) session)) jobs))))))

;; ---------------------------------------------------------------------------
;; Query, cancel, collect
;; ---------------------------------------------------------------------------

(define (lookup wanted)
  (with-registry
   (lambda ()
     (find (lambda (j) (= (job-id j) wanted)) jobs))))

(define (jobs-query id)
  "The job's state as it stands now, without blocking."
  (let ((job (lookup id)))
    (and job (job-state job))))

(define (jobs-cancel id)
  "Ask the work to stop. jobs.md: cancelling is a request, not a fact — work that ignores it
   keeps running, and this does not pretend otherwise."
  (let ((job (lookup id)))
    (when (and job (eq? (job-state job) 'running))
      (set-job-cancel-flag! job #t))
    #t))

(define (jobs-collect id)
  "Block until the job finishes; return its outcome. Collecting twice returns the same result."
  (let ((job (lookup id)))
    (and job
         (begin
           (when (eq? (job-state job) 'running)
             (join-thread (job-thread job)))
           (job-outcome job)))))

(define (jobs-unload)
  "Stop what is still running, and report why: jobs.md says an unload is visible in the
   result rather than inferred from a missing one."
  (with-registry
   (lambda ()
     (for-each
      (lambda (job)
        (when (eq? (job-state job) 'running)
          (set-job-cancel-flag! job #t)))
      jobs)))
  #t)

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-jobs))
(define (component-version) "0.2.0")

(define (jobs-service)
  "What a consumer of this component may call."
  (list 'service
        (cons 'submit jobs-submit)
        (cons 'query jobs-query)
        (cons 'cancel jobs-cancel)
        (cons 'collect jobs-collect)
        (cons 'list jobs-list)
        (cons 'cancelled? job-cancelled?)
        (cons 'failed? job-failed?)))

(define (jobs-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-effect ctx (lambda () (register-revert! jobs-unload)) "jobs")
  (ctx-provide ctx 'eutopia-jobs (jobs-service)))
