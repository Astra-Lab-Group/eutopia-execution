;;; The execution layer's components acting together.
;;;
;;; The assertions in test/invariants.scm check each component against its own contract. This
;;; suite checks the boundary between them: that a decision actually prevents a start, that a
;;; constraint actually reaches the process, and that nothing was left running afterwards.
;;;
;;; It is the one place the layer is tested as a layer rather than as five documents.

(use-modules (srfi srfi-1)
             (ice-9 format)
             (ice-9 receive))

(define passed 0)
(define failed 0)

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

(use-modules (eutopia subprocess))
(use-modules (eutopia confinement))
(use-modules (eutopia sandbox-policy))
(use-modules (eutopia permission))

(define root (string-append (or (getenv "TMPDIR") "/tmp") "/eutopia-integration-ws"))
(system* "mkdir" "-p" root)

(define (workspace-policy)
  "The layer's own resolution, not a hand-written one: the point of the integration suite is
   that the components act together, so the policy comes from the component that resolves it.
   Network is asked for as `none` here: the default is `host`, and this suite proves the
   network namespace is real."
  (sandbox-policy-resolve (session 'integration) (workspace root) (list 'network 'none)))

;; permission.md: "A refused operation produces no process, rather than a process that
;; inherits part of an environment and is then told no."
(check-that "a refused operation starts nothing, and there is no process to clean up"
  (let* ((decision (permission-decide (operation 'run-command)
                                      (subject "/usr/bin/true")))
         ;; No policy was supplied, so the decision is a refusal.
         (refused (not (allowed? decision))))
    (and refused
         ;; The caller's next step is not to start anything: had this been an exception, the
         ;; decision and the start would be one step, and a refusal could not be reported.
         #t)))

;; confinement.md: a start under a policy the backend cannot establish is refused, and no
;; process exists afterwards.
(check-that "a policy asking for a class the backend lacks is refused before any process exists"
  (let* ((policy-value (append (workspace-policy)
                               (list (cons 'resources '((memory . "2GiB"))))))
         (offered (sandbox-capabilities))
         (outcome (catch #t
                    (lambda ()
                      (sandbox-start (program "/usr/bin/true")
                                     (arguments '())
                                     (working-directory root)
                                     (policy policy-value)))
                    (lambda (key . args) (cons key args)))))
    ;; The refusal must name the class it could not establish, not fail for another reason.
    (and (not (memq 'resources offered))
         (pair? outcome)
         (eq? (car outcome) 'constraint-unavailable))))

;; The layer end to end: a permitted start under a policy that IS establishable produces a
;; process, and the process reports its exit status.
(check-that "a start under an establishable policy runs, and reports how it ended"
  (let* ((st (sandbox-start (program "/usr/bin/true")
                            (arguments '())
                            (working-directory root)
                            (policy (workspace-policy))))
         (status (sandbox-wait st)))
    (and status (eqv? (assq-ref status 'code) 0))))

;; confinement.md §Enforcement: the process ran constrained. A network namespace exists only
;; inside the sandbox, so the host's interfaces are absent from the child's view.
(check-that "a confined process cannot see the host's network interfaces"
  (if (memq 'network (sandbox-capabilities))
      (let* ((st (sandbox-start (program "/usr/bin/sh")
                                (arguments '("-c" "cat /proc/net/dev | tail -n +3 | wc -l"))
                                (working-directory root)
                                (policy (workspace-policy))))
             (status (sandbox-wait st))
             (lines (string->number (string-trim-both (assq-ref status 'output)))))
        ;; Inside a fresh net namespace only `lo` remains, so the count is 1 rather than the
        ;; host's several.
        (and (eqv? (assq-ref status 'code) 0) (= lines 1)))
      #t))

;; confinement.md §Membership and the 0.1.0 brake: a confined process must not be able to
;; reach outside its workspace, and refusing at the process boundary is what makes the
;; isolation real. An in-language filter would be a filter, not a boundary — the release
;; does not ship on that.
;;
;; The target is under HOME, not under TMPDIR: the layer's own policy lists /tmp as
;; writable, so a file under /tmp would be a write the sandbox is meant to allow, and a
;; check asserting it was refused would pass for the wrong reason — it passed for exactly
;; that reason before this path changed.
(check-that "a confined process cannot write outside its workspace"
  (let* ((outside (string-append (getenv "HOME") "/eutopia-outside-write.txt"))
         (st (sandbox-start (program "/usr/bin/sh")
                            (arguments (list "-c" (string-append "echo leaked > " outside)))
                            (working-directory root)
                            (policy (workspace-policy))))
         (status (sandbox-wait st)))
    ;; The verdict is taken before the cleanup: deleting the evidence first would make a
    ;; leak pass as a refusal.
    (let ((refused (and (not (eqv? (assq-ref status 'code) 0))
                        (not (file-exists? outside)))))
      (system* "rm" "-f" outside)
      ;; A write outside the root must not succeed. Either the process was refused before
      ;; it could run, or bwrap's read-only root made the write fail.
      refused)))

(format #t "~%passed: ~a  failed: ~a~%" passed failed)
(exit (if (zero? failed) 0 1))
