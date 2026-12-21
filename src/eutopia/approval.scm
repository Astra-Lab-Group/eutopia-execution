;;; eutopia-approval — asking before an operation with consequences.
;;;
;;; Written from docs/approval.md. A request names the operation, what it will do, and what
;;; answers are possible. A missing answerer fails closed, and that refusal is
;;; distinguishable from a human's refusal.
;;;
;;; A decision is a chain of sources, each answering allow, deny or ask. `ask` is first-class
;;; abstention: the source declines and the next one is consulted. An exhausted chain denies —
;;; uncertainty is never permission. Every decision is recorded with the source that made it.
;;;
;;; The sources are values, not components: which rule catalogue or model decides is a
;;; deployment's configuration, and a provider is a value of `config` (architecture.md).

(define-module (eutopia approval)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:use-module (eutopia cordis)
  #:use-module (eutopia service)
  #:export (component-provides component-version
            approval-effect-body approval-service
            approval-request
            approval-await
            approval-decide
            approval-chain
            make-decision decision-kind decision-reason
            allow? deny? abstain?
            allow-once? allow-always? refused?
            make-grants grant! granted? grants-of revoke! revoke-all!
            refused-for-absence?
            answer-kind
            ;; The keyword forms the contract is written in.
            operation consequence options answerer
            source))

(define-syntax operation
  (syntax-rules () ((_ value) (list 'operation value))))
(define-syntax consequence
  (syntax-rules () ((_ value) (list 'consequence value))))
(define-syntax options
  (syntax-rules () ((_ value) (list 'options value))))
(define-syntax answerer
  (syntax-rules () ((_ value) (list 'answerer value))))
(define-syntax source
  (syntax-rules () ((_ name decide) (list 'source name decide))))

(define (field fields key)
  (let ((p (assq key fields)))
    (and p (cadr p))))

;; ---------------------------------------------------------------------------
;; The request
;; ---------------------------------------------------------------------------

;; approval.md: names the operation, what it will do, and what the answer allows.
(define (approval-request . fields)
  (let ((op (field fields 'operation))
        (consq (field fields 'consequence))
        (opts (field fields 'options)))
    (when (not op)
      (error "approval: a request must name the operation it is about"))
    (when (not (string? consq))
      (error "approval: a request must state the consequence in words a person can judge"))
    (list (cons 'operation op)
          (cons 'consequence consq)
          (cons 'options (or opts '(allow-once allow-always refuse))))))

;; ---------------------------------------------------------------------------
;; The answer
;; ---------------------------------------------------------------------------

;; approval.md §What an answer means: allow-once, allow-always, refuse — and a refusal
;; because nobody answered is distinguishable from a refusal by a person.
(define-record-type <answer>
  (make-answer kind)
  answer?
  (kind answer-kind))

(define (allow-once? a) (and (answer? a) (eq? (answer-kind a) 'allow-once)))
(define (allow-always? a) (and (answer? a) (eq? (answer-kind a) 'allow-always)))
(define (refused? a) (and (answer? a) (memq (answer-kind a) '(refuse absent))))
(define (refused-for-absence? a) (and (answer? a) (eq? (answer-kind a) 'absent)))

;; ---------------------------------------------------------------------------
;; Asking
;; ---------------------------------------------------------------------------

(define (approval-await request . fields)
  "Ask the answerer, and answer. approval.md §When nobody answers: a missing answerer fails
   closed — unattended operation is when the consequential operations happen."
  (let ((answerer (field fields 'answerer)))
    (cond
     ((not answerer) (make-answer 'absent))
     ((not (procedure? answerer)) (make-answer 'absent))
     (else
      (let ((reply (catch #t (lambda () (answerer request)) (lambda (key . args) 'absent))))
        (cond ((memq reply '(allow-once allow-always refuse)) (make-answer reply))
              ;; An answerer that says nothing usable has not answered.
              ((eq? reply 'absent) (make-answer 'absent))
              (else (make-answer 'refuse))))))))

;; ---------------------------------------------------------------------------
;; A decision from one source
;; ---------------------------------------------------------------------------

;; approval.md §The chain: each source answers allow, deny or ask; anything else abstains.
(define-record-type <decision>
  (make-decision-record kind reason)
  decision?
  (kind   decision-kind)
  (reason decision-reason))

(define (make-decision kind . args)
  "A source's answer: `allow`, `deny`, or `ask` (abstention), with an optional reason.
   A value outside the three is not a decision this harness offered, so it abstains."
  (let ((k (if (memq kind '(allow deny ask)) kind 'ask))
        (reason (and (pair? args) (car args))))
    (make-decision-record k reason)))

(define (allow? d) (and (decision? d) (eq? (decision-kind d) 'allow)))
(define (deny? d) (and (decision? d) (eq? (decision-kind d) 'deny)))
(define (abstain? d) (and (decision? d) (eq? (decision-kind d) 'ask)))

;; ---------------------------------------------------------------------------
;; The chain
;; ---------------------------------------------------------------------------

;; approval.md §The chain: a source that throws or answers something outside the three
;; abstains and the chain continues; the harness owns the options and re-checks the shape.
(define (chain-sources spec)
  "The sources a configuration names, in order. A source is `(name decide)` where DECIDE is a
   procedure of the request answering allow, deny or ask."
  (let ((p (and (list? spec) (assq 'sources spec))))
    (if p
        (let ((entries (if (list? (cadr p)) (cadr p) '())))
          (filter (lambda (s)
                    (and (pair? s) (eq? (car s) 'source) (pair? (cdr s))))
                  entries))
        '())))

(define (approval-chain request sources)
  "Run the chain over REQUEST. Each source answers with a decision; an abstention passes to
   the next; an exhausted chain abstains, and the caller asks a human.

   Returns `(decision . source-name)`: the source that decided, or `exhausted` when no source
   did."
  (let loop ((ss sources))
    (if (null? ss)
        (cons (make-decision 'ask "the decision chain is exhausted") 'exhausted)
        (let* ((s (car ss))
               (name (and (pair? s) (cadr s)))
               (decide (and (pair? s) (pair? (cddr s)) (caddr s))))
          (let ((reply (catch #t
                         (lambda () (decide request))
                         (lambda (key . args)
                           (make-decision 'ask
                                          (format #f "source ~a failed: ~a" name key))))))
            (let ((d (if (decision? reply) reply (make-decision 'ask "not a decision"))))
              (if (abstain? d)
                  (loop (cdr ss))
                  (cons d name))))))))

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-approval))
(define (component-version) "0.1.0")

(define (approval-decide . fields)
  "Decide one operation: run the chain, and ask a human when every source abstains.

   Fields: `request` (required), `answerer` (a procedure of the request answering
   allow-once / allow-always / refuse), `sources` (the chain; `((source name decide) ...)`),
   `grants` (the grant table; an allow-always answer is recorded there and an operation
   already granted there is allowed without asking), `session` (what a grant is scoped to).

   A denial from the chain is final; an allow is final; an exhausted chain asks the answerer,
   and an absent answerer denies — never allows."
  (let* ((request (field fields 'request))
         (answerer (field fields 'answerer))
         (spec (field fields 'sources))
         (grants (field fields 'grants))
         (session (field fields 'session))
         (op (and (pair? request) (let ((p (assq 'operation request)))
                                    (and p (cdr p))))))
    (if (not request)
        (make-decision 'deny "no request to decide")
        (if (and grants op (granted? grants session op))
            (make-decision 'allow (format #f "granted:~a" op))
            (let* ((sources (chain-sources spec))
                   (outcome (approval-chain request sources))
                   (decision (car outcome))
                   (who (cdr outcome)))
              (cond
               ((deny? decision) decision)
               ((allow? decision) decision)
               (else
                ;; the chain abstained everywhere: ask a human, and a missing human denies.
                (let ((answer (approval-await request (list 'answerer answerer))))
                  (cond ((allow-once? answer)
                         (make-decision 'allow (format #f "human:~a:allow-once" who)))
                        ((allow-always? answer)
                         (when (and grants op) (grant! grants session op))
                         (make-decision 'allow (format #f "human:~a:allow-always" who)))
                        ((refused-for-absence? answer) (make-decision 'deny "no answerer"))
                        (else (make-decision 'deny "refused by a human")))))))))))

;; ---------------------------------------------------------------------------
;; Grants: allow-always, recorded and revocable
;; ---------------------------------------------------------------------------
;;
;; approval.md §What an answer means: "`allow-always` is recorded where the deployment can
;; find it. A grant nobody can list is a grant nobody can revoke, and a permission that only
;; accumulates is a permission that decays."
;;
;; A grant is scoped to the operation class (never to everything) and to the session unless
;; the deployment says otherwise. This table lives with the service, so two approvals loads
;; do not share grants.

(define (make-grants)
  "A grant table: (session . operation) pairs."
  (make-hash-table))

(define (grant-key session op) (cons session op))

(define (grant! grants session op)
  "Record that OPERATION is granted for SESSION without asking again."
  (hash-set! grants (grant-key session op) #t)
  #t)

(define (granted? grants session op)
  (and (hash-ref grants (grant-key session op)) #t))

(define (grants-of grants)
  "The grants this deployment holds, as (session operation) pairs a human can list."
  (map car (hash-map->list (lambda (k v) (cons k v)) grants)))

(define (revoke! grants session op)
  "Drop one grant: the operation asks again next time."
  (hash-remove! grants (grant-key session op))
  #t)

(define (revoke-all! grants)
  "Drop every grant."
  (hash-clear! grants)
  #t)

(define (asked-for? declared op)
  "Whether a deployment's declaration names OP as an operation with a consequence.

   approval.md §When an approval is asked for: the declaration is an operation class, a list
   of them, or nothing. Nothing means nobody is asked — §What the deployment leaves unnamed
   has no human in it."
  (cond
   ((not declared) #f)
   ((eq? declared 'all) #t)
   ((list? declared) (and (memq op declared) #t))
   (else (eq? op declared))))

(define (approval-service config . rest)
  "What a consumer of this component may call.

   ANSWERER is a procedure of no arguments answering the answerer to ask when the chain
   abstains (the deployment provides it as `eutopia-answerer`). It is read when a decision
   is made, not when the service is built: the answerer is provided after the effect
   bodies have run. A caller may also name an `answerer` in its decide fields.

   ASKS-FOR is the deployment's declaration of which operations have a consequence
   (approval.md §When an approval is asked for): `ask-for` in the config names an operation
   class, a list of them, or nothing. §What the deployment leaves unnamed has no human in
   it: a tool asks through this service, and the service answers whether there is anybody
   to ask. A deployment that names nothing asks nobody."
  (let* ((configured (and (list? config) (assq 'sources config)))
         (declared (let ((p (and (list? config) (assq 'ask-for config))))
                     (and p (cadr p))))
         (asks-for (lambda (op) (asked-for? declared op)))
         (grants (make-grants))
         (answerer-of (if (and (pair? rest) (procedure? (car rest))) (car rest) (lambda () #f))))
    (list 'service
          (cons 'request approval-request)
          (cons 'await approval-await)
          ;; asked-for?: whether the deployment asked for a human on this operation. A tool
          ;; consults this before it asks, so a prompt nobody configured is never shown.
          (cons 'asked-for? asks-for)
          ;; decide takes the same variadic fields approval-decide does. A caller that does
          ;; not name grants gets this service's table, so an allow-always answered once is
          ;; remembered and an operation it covers runs without asking again. A caller that
          ;; names no answerer gets the deployment's: the chain abstains and a human is asked.
          (cons 'decide (lambda args
                          ;; ARGS are the variadic fields approval-decide takes:
                          ;; ((request ...) (session ...) ...) - an association list of
                          ;; (key value) pairs, each pair a list, so assq reads it directly.
                          ;; (The original wrapper assq'd (car args), a single (key value)
                          ;; list, which threw; every decide therefore failed.)
                          (let* ((mine (if (assq 'grants args) '() (list (list 'grants grants))))
                                 (ans (if (assq 'answerer args) '()
                                          (let ((a (answerer-of)))
                                            (if (procedure? a) (list (list 'answerer a)) '())))))
                            (apply approval-decide (append args mine ans)))))
          ;; allow?: whether a decision permits the operation (its kind is allow).
          ;; The decision's own predicate, published under its own name so a caller that
          ;; holds a decision (from `decide`) can read the answer without importing this
          ;; module. (A caller that asked for `allowed?` was asking for eutopia-permission's
          ;; predicate, a different component's record.)
          (cons 'allow? allow?)
          (cons 'chain approval-chain)
          (cons 'sources (lambda ()
                           (if configured
                               (chain-sources (list 'sources (cadr configured)))
                               '())))
          (cons 'grant! (lambda (session op) (grant! grants session op)))
          (cons 'granted? (lambda (session op) (granted? grants session op)))
          (cons 'grants (lambda () (grants-of grants)))
          (cons 'revoke! (lambda (session op) (revoke! grants session op))))))

(define (approval-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-approval
               ;; the answerer is provided on the root after every effect body has run, so
               ;; it is read from the root (not this derived ctx, whose view is the snapshot
               ;; taken while the body ran) and only when a decision is made.
               (approval-service config
                                 (lambda () (ctx-ref/unchecked (ctx-root ctx) 'eutopia-answerer #f)))))
