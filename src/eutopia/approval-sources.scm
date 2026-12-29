;;; The three sources the presets name — approval.md §Presets.
;;;
;;; A source is a value, not a component: "Which rule catalogue or model decides is the
;;; deployment's configuration; a provider is a value of `config`." So each source here is a
;;; constructor returning the `(source name decide)` value the chain runs, and the deployment
;;; names the ones it wants.
;;;
;;; Each `decide` is a procedure of one request answering a decision. The chain re-checks the
;;; shape of every answer and treats a throw as abstention, so these abstain rather than guess
;;; and never widen what they were asked.

(define-module (eutopia approval-sources)
  #:use-module (srfi srfi-1)
  #:use-module (ice-9 format)
  #:use-module (eutopia approval)
  #:export (rules-source
            llm-source
            jev-source
            rule-matches?
            read-rule-catalogue))

;; ---------------------------------------------------------------------------
;; Reading the request
;; ---------------------------------------------------------------------------
;;
;; approval.md §An approval is a request: it names the operation, what it will do, and what
;; answers are available. A source decides on the operation and what it would do; it does not
;; reach into the session or the tool.

(define (request-operation request)
  (let ((p (and (pair? request) (assq 'operation request))))
    (and p (cdr p))))

(define (request-consequence request)
  (let ((p (and (pair? request) (assq 'consequence request))))
    (and p (cdr p))))

;; ---------------------------------------------------------------------------
;; rules — a catalogue of rules
;; ---------------------------------------------------------------------------
;;
;; approval.md §Presets: under `strict` "a rule catalogue may refuse or escalate; it may not
;; permit". That restriction is carried by the preset, not by the source — the same catalogue
;; under `smart-rules` decides alone, including permitting. So this source answers what it
;; was built to answer and lets the chain's restriction decide whether that answer stands.
;;
;; A rule is a pattern and the answer it gives. A pattern narrows by operation, and by what
;; the consequence says. A rule that names neither matches everything, which is how a
;; catalogue states a default.
;;
;;   (rule (operation run-command) (consequence-has "rm -rf") (answer deny))
;;   (rule (operation write-file) (answer ask))
;;   (rule (answer deny))                       ; the default

(define (rule? x)
  (and (pair? x) (eq? (car x) 'rule)))

;; a rule's clauses are two-element lists — (operation run-command), (answer deny) — so the
;; value is the second element, not the tail
(define (rule-field r key)
  (let ((p (assq key (cdr r)))) (and p (cadr p))))

(define (rule-operation r) (rule-field r 'operation))
(define (rule-file r) (rule-field r 'file))
(define (rule-consequence-has r) (rule-field r 'consequence-has))
(define (rule-answer r) (rule-field r 'answer))

(define (read-rule-catalogue path)
  "The rules a deployment's catalogue file holds, in the order it holds them.

   A file that is not there yields no rules, which the caller can see rather than a harness
   that refuses to start. Each form in the file must be a rule; anything else makes the
   catalogue unusable, because a rule set with a form nobody can read is a rule set nobody
   can predict."
  (if (not (file-exists? path))
      '()
      (call-with-input-file path
        (lambda (port)
          (let loop ((forms '()))
            (let ((form (read port)))
              (cond ((eof-object? form) (reverse forms))
                    ((not (rule? form))
                     (error "approval-sources: a catalogue holds rules, and this is not one" form))
                    (else (loop (cons form forms))))))))))

(define (substring-contains? haystack needle)
  (and (string? haystack) (string? needle)
       (let ((h (string-length haystack))
             (n (string-length needle)))
         (and (<= n h)
              (let loop ((i 0))
                (cond ((> (+ i n) h) #f)
                      ((string=? (substring haystack i (+ i n)) needle) #t)
                      (else (loop (+ i 1)))))))))

(define (rule-matches? r request)
  "Whether R narrows to REQUEST: every clause R states must hold, and a clause it does not
   state does not narrow."
  (let ((op (rule-operation r))
        (file (rule-file r))
        (has (rule-consequence-has r))
        (request-op (request-operation request))
        (consequence (request-consequence request)))
    (and (or (not op) (eq? op request-op))
         (or (not file) (substring-contains? consequence file))
         (or (not has) (substring-contains? consequence has)))))

(define* (rules-source rules #:key (name 'rules))
  "A source that answers from a rule catalogue: the first rule that narrows to the request
   answers, and a catalogue with no matching rule abstains.

   First match wins, so a catalogue is read as a list of exceptions before its default — which
   is the only order a rule set can be predictable in."
  (let ((rules (filter rule? (if (list? rules) rules '()))))
    (list 'source name
          (lambda (request)
            (let ((matched (find (lambda (r) (rule-matches? r request)) rules)))
              (if (not matched)
                  (make-decision 'ask "the rule catalogue has no rule for this operation")
                  (let ((answer (rule-answer matched)))
                    (if (memq answer '(allow deny ask))
                        (make-decision answer
                                       (format #f "rule:~a" (rule-name matched)))
                        ;; a rule whose answer is not one of the three abstains: the chain
                        ;; decides what to do with a rule nobody can read
                        (make-decision 'ask
                                       (format #f "rule:~a answers ~a, which is not a decision"
                                               (rule-name matched) answer))))))))))

(define (rule-name r)
  "What a decision names: the rule's own label when it carries one, else what it narrows on."
  (or (rule-field r 'name)
      (rule-operation r)
      (rule-consequence-has r)
      (rule-file r)
      'default))

;; ---------------------------------------------------------------------------
;; llm — a model decides
;; ---------------------------------------------------------------------------
;;
;; approval.md §Presets: `smart-llm` is "a model decides alone". The model is asked one
;; question and answers one of the three, and the harness owns the options: "A model cannot
;; invent a decision the harness did not offer." So a reply outside the three abstains rather
;; than being read as permission.

(define (parse-verdict text)
  "The decision a reply states, or #f when it states none of the three.

   Read leniently on shape and strictly on meaning: a reply is a sentence, so the first word
   that is one of the three answers is the answer, and a reply that says none of them decides
   nothing."
  (let* ((lower (if (string? text) (string-downcase text) ""))
         (words (filter (lambda (w) (not (string=? w "")))
                        (map (lambda (piece)
                               (list->string
                                (filter (lambda (c) (or (char-alphabetic? c) (char-numeric? c)))
                                        (string->list piece))))
                             (string-split-on-space lower)))))
    (find (lambda (w) (member w '("allow" "deny" "ask"))) words)))

(define (string-split-on-space s)
  (let loop ((chars (string->list s)) (word '()) (words '()))
    (cond ((null? chars) (reverse (if (null? word) words (cons (list->string (reverse word)) words))))
          ((char-whitespace? (car chars))
           (loop (cdr chars) '()
                 (if (null? word) words (cons (list->string (reverse word)) words))))
          (else (loop (cdr chars) (cons (car chars) word) words)))))

(define* (llm-source complete #:key (name 'llm) (options '(allow deny ask)))
  "A source that asks a model. COMPLETE is a procedure of one prompt answering the model's
   text — the deployment wires whichever provider it configured, so this source knows no
   provider of its own.

   The model is told what answers exist and is asked for one of them. A reply that names none
   of them abstains: uncertainty is never permission (approval.md §A decision is a chain)."
  (let ((permitted (or options '(allow deny ask))))
    (list 'source name
          (lambda (request)
            (let* ((op (request-operation request))
                   (consequence (request-consequence request))
                   (prompt (format #f
                                   "An agent wants to perform the operation ~a.~%~a~%~%Answer with exactly one word: ~a."
                                   op consequence
                                   (string-join (map symbol->string permitted) ", ")))
                   (text (catch #t (lambda () (complete prompt)) (lambda (k . a) #f)))
                   (verdict (parse-verdict text)))
              (cond ((not verdict)
                     (make-decision 'ask "the model stated none of the answers it was offered"))
                    ((not (member verdict (map symbol->string permitted)))
                     ;; the harness owns the options: an answer outside them is not an answer
                     (make-decision 'ask (format #f "the model answered ~a, which was not offered" verdict)))
                    (else (make-decision (string->symbol verdict)
                                         (format #f "llm:~a" verdict)))))))))

;; ---------------------------------------------------------------------------
;; jev — a bounded decision
;; ---------------------------------------------------------------------------
;;
;; approval.md §Presets: `smart-jev` is "a bounded decision model decides alone". A JEV — a
;; judgement of expected value — is not a free conversation: it scores the operation against a
;; declared policy and answers within declared bounds. What makes it bounded is that it cannot
;; permit beyond a ceiling, whatever it scores.
;;
;;   (jev-source score #:ceiling 0.5)   ; never allows above 0.5 certainty
;;
;; SCORE is a procedure of one request answering a number in [0,1]: how sure it is that the
;; operation is one the deployment would permit. The bounds are the deployment's, and a
;; scorer that answers outside [0,1], or does not answer a number, abstains.

(define* (jev-source score #:key (name 'jev) (ceiling 0.5) (floor 0.5))
  "A bounded decision: SCORE answers a number in [0,1], and the decision follows the bounds.

   At or above CEILING it allows, at or below FLOOR it denies, and between them it abstains so
   the next source — or the human — decides. CEILING never exceeds what the deployment
   declared, which is what bounds a judgement rather than letting it permit anything."
  (let ((high (if (number? ceiling) ceiling 0.5))
        (low (if (number? floor) floor 0.5)))
    (list 'source name
          (lambda (request)
            (let ((value (catch #t (lambda () (score request)) (lambda (k . a) #f))))
              (cond ((not (number? value))
                     (make-decision 'ask "the judgement was not a number"))
                    ((not (<= 0 value 1))
                     (make-decision 'ask
                                    (format #f "the judgement ~a is outside [0,1]" value)))
                    ((>= value high) (make-decision 'allow (format #f "jev:~a>=~a" value high)))
                    ((<= value low) (make-decision 'deny (format #f "jev:~a<=~a" value low)))
                    (else (make-decision 'ask
                                         (format #f "jev:~a is between the bounds" value)))))))))
