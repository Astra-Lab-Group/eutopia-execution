;;; eutopia-permission — the decision that precedes a start, and the policy it reads.
;;;
;;; Written from docs/permission.md. A decision names an operation, a subject and a workspace,
;;; and answers allowed or refused with a rule. It creates no process and opens no file.

(define-module (eutopia permission)
  #:use-module (eutopia cordis)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:export (
            component-provides component-version
            permission-effect-body permission-service service-ref
            permission-decide
            allowed? refused?
            refusal-rule
            make-policy
            policy?
            ;; The keyword forms the contract is written in.
            operation subject session))

(define-syntax operation
  (syntax-rules () ((_ value) (list 'operation value))))
(define-syntax subject
  (syntax-rules () ((_ value) (list 'subject value))))
(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))

(define (field fields key)
  (let ((p (assq key fields)))
    (and p (cadr p))))

;; ---------------------------------------------------------------------------
;; A decision is a value
;; ---------------------------------------------------------------------------

(define-record-type <decision>
  (make-decision allowed? rule)
  decision?
  (allowed? decision-allowed)
  (rule     decision-rule))

(define (allowed? d) (and (decision? d) (decision-allowed d)))
(define (refused? d) (and (decision? d) (not (decision-allowed d))))

(define (refusal-rule d)
  "The rule a refusal names. permission.md: `(refused)` alone tells nobody anything."
  (and (decision? d) (decision-rule d)))

;; ---------------------------------------------------------------------------
;; The policy
;; ---------------------------------------------------------------------------

;; permission.md §The policy it reads: "Permission reads the resolved policy; it does not hold
;; a second copy of it." The policy here is the resolved one, handed in by the caller — this
;; component never resolves it, and never consults a session directly.
(define-record-type <policy>
  (make-policy rules)
  policy?
  (rules policy-rules))

;; A rule is (operation predicate rule-name). The predicate is given the subject and answers
;; whether the rule covers it.
(define (rule-matches? rule operation-name subject-value)
  (and (eq? (first rule) operation-name)
       ((second rule) subject-value)))

;; ---------------------------------------------------------------------------
;; The decision
;; ---------------------------------------------------------------------------

(define (permission-decide . fields)
  "Decide whether one operation is permitted.
   permission.md §Defaults: a component whose configuration names no policy refuses every
   operation, rather than allowing what it does not understand."
  (let* ((op (field fields 'operation))
         (subj (field fields 'subject))
         (pol (field fields 'policy)))
    (if (not (policy? pol))
        (make-decision #f 'no-policy)
        (let ((matching (find (lambda (rule) (rule-matches? rule op subj))
                              (policy-rules pol))))
          (if matching
              (make-decision #t (third matching))
              (make-decision #f 'not-covered))))))

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-permission))
(define (component-version) "0.1.0")

(define (service-ref service key)
  "The operation KEY of SERVICE; one it does not carry is an error at the call site."
  (let ((p (assq key (cdr service))))
    (if p (cdr p) (error "eutopia-permission: the service has no" key))))

(define (permission-service)
  "What a consumer of this component may call."
  (list 'service
        (cons 'decide permission-decide)
        (cons 'allowed? allowed?)
        (cons 'refused? refused?)
        (cons 'refusal-rule refusal-rule)))

(define (permission-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-permission (permission-service)))

