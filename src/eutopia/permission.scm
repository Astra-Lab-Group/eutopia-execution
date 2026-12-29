;;; eutopia-permission — the decision that precedes a start, read off the resolution.
;;;
;;; Written from docs/permission.md. A decision names an operation, a subject and a session,
;;; and answers allowed or refused with the rule that decided. It creates no process and
;;; opens no file.
;;;
;;; The policy is the sandbox's resolution, read; there is no second policy here. A
;;; component that held its own rules would be a second boundary, and the two would
;;; disagree exactly when it mattered.

(define-module (eutopia permission)
  #:use-module (eutopia service)
  #:use-module (eutopia cordis)
  #:use-module (eutopia confinement)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-9)
  #:use-module (ice-9 format)
  #:export (
            component-provides component-version
            permission-effect-body permission-service
            permission-decide
            allowed? refused?
            refusal-rule
            ;; The keyword forms the contract is written in.
            operation subject session policy))

(define-syntax operation
  (syntax-rules () ((_ value) (list 'operation value))))
(define-syntax subject
  (syntax-rules () ((_ value) (list 'subject value))))
(define-syntax session
  (syntax-rules () ((_ value) (list 'session value))))
(define-syntax policy
  (syntax-rules () ((_ value) (list 'policy value))))

(define (field fields key)
  ;; A field is `(name value)`, so its value is the cadr — not the cdr, which is a list
  ;; holding the value. A malformed field (not a pair) is skipped rather than raised over.
  (let ((p (and (list? fields) (assq key (filter pair? fields)))))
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
;; Reading a resolution
;; ---------------------------------------------------------------------------

(define (resolution-field resolution key)
  (let ((p (and (list? resolution) (assq key resolution))))
    (and p (cdr p))))

(define (beneath-any? path roots)
  "Whether PATH is inside one of ROOTS. Membership is confinement's one rule: the canonical
   path beneath the canonical root (confinement.md §Membership)."
  (any (lambda (root)
         (and (string? root) (sandbox-path-inside? path root)))
       (or roots '())))

(define (fs-part resolution key)
  "One field of the resolution's `filesystem`."
  (let* ((fs (resolution-field resolution 'filesystem))
         (inner (and (list? fs) (filter pair? fs))))
    (let ((p (assq key inner))) (and p (cdr p)))))

(define (read-filesystem-write resolution path mode-name)
  "A write decision from the resolution's `filesystem`: allowed when the path is beneath a
   writable root. The rule a refusal names is the field it read."
  (let ((writable (fs-part resolution 'writable)))
    (if (beneath-any? path writable)
        (make-decision #t mode-name)
        (make-decision #f (if (null? (or writable '())) 'read-only 'not-covered)))))

(define (read-filesystem-read resolution path)
  "A read decision: allowed when the path is beneath the root or a read-only path."
  (let* ((root (fs-part resolution 'root))
           (read-only (fs-part resolution 'read-only))
           (mode (or (resolution-field resolution 'mode) 'workspace-write)))
    (if (beneath-any? path (cons root read-only))
        (make-decision #t mode)
        (make-decision #f 'not-covered))))

(define (read-process resolution)
  "A command decision from the resolution's `process`: a resolution that confines the
   process permits it; one that does not confine it refuses."
  (let ((m (or (resolution-field resolution 'mode) 'workspace-write)))
    (if (eq? (resolution-field resolution 'process) 'isolated)
        (make-decision #t m)
        (make-decision #f 'danger-full-access))))

(define (read-network resolution)
  "A connection decision from the resolution's `network`."
  (if (eq? (resolution-field resolution 'network) 'none)
      (make-decision #f 'network-none)
      (make-decision #t 'network-host)))

(define (permission-read resolution op subj)
  "Read the decision for OPERATION on SUBJECT off RESOLUTION. An operation no field covers
   is refused (`not-covered`): permission allows what the policy names."
  (case op
    ((write-file write edit patch)
     (read-filesystem-write resolution subj 'workspace-write))
    ((read-file read)
     (read-filesystem-read resolution subj))
    ((run-command command)
     (read-process resolution))
    ((connect)
     (read-network resolution))
    (else (make-decision #f 'not-covered))))

;; ---------------------------------------------------------------------------
;; The decision
;; ---------------------------------------------------------------------------

(define (permission-decide . fields)
  "Decide whether one operation is permitted.

   FIELDS: `operation`, `subject`, and `policy` — the resolution the caller already
   resolved, handed in as a value. permission.md §The policy it reads: \"Permission reads the
   resolved policy; it does not hold a second copy of it.\" This component never resolves a
   policy and never consults a session. §Defaults: a component with no policy refuses every
   operation it is asked about, rather than allowing what it does not understand."
  (let* ((op (field fields 'operation))
         (subj (field fields 'subject))
         (pol (field fields 'policy))
         (resolution (and (list? pol) (assq 'filesystem pol) pol)))
    (if (not resolution)
        (make-decision #f (if pol 'not-covered 'no-policy))
        (permission-read resolution op subj))))

;; ---------------------------------------------------------------------------
;; The component
;; ---------------------------------------------------------------------------

(define (component-provides) '(eutopia-permission))
(define (component-version) "0.2.0")

(define (permission-service ctx)
  "What a consumer of this component may call.

   The caller hands in the resolution it already resolved (`(policy resolution)`); this
   component never resolves one, and never consults a session."
  (list 'service
        (cons 'decide permission-decide)
        (cons 'allowed? allowed?)
        (cons 'refused? refused?)
        (cons 'refusal-rule refusal-rule)))

(define (permission-effect-body ctx config)
  "The component's effect body. The kernel calls it as `(body instance-ctx config)`."
  (ctx-provide ctx 'eutopia-permission (permission-service ctx)))
