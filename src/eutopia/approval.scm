;;; eutopia-approval — asking a human before an operation with consequences.
;;;
;;; Written from docs/approval.md. A request names the operation, what it will do, and what
;;; answers are possible. A missing answerer fails closed, and that refusal is
;;; distinguishable from a human's refusal.

(define-module (eutopia approval)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:export (approval-request
            approval-await
            allow-once? allow-always? refused?
            refused-for-absence?
            answer-kind
            ;; The keyword forms the contract is written in.
            operation consequence options answerer))

(define-syntax operation
  (syntax-rules () ((_ value) (list 'operation value))))
(define-syntax consequence
  (syntax-rules () ((_ value) (list 'consequence value))))
(define-syntax options
  (syntax-rules () ((_ value) (list 'options value))))
(define-syntax answerer
  (syntax-rules () ((_ value) (list 'answerer value))))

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
      (let ((reply (catch #t answerer (lambda (key . args) 'absent))))
        (cond ((memq reply '(allow-once allow-always refuse)) (make-answer reply))
              ;; An answerer that says nothing usable has not answered.
              ((eq? reply 'absent) (make-answer 'absent))
              (else (make-answer 'refuse))))))))
