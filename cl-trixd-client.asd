(asdf:defsystem "cl-trixd-client"
  :description "Common Lisp client for the TrinityX daemon API"
  :version "0.2.0"
  :depends-on ("yason" "cl-ppcre" "quri" "cffi" "cl-base64" "ironclad")
  :serial t
  :components ((:file "src/core") (:file "src/transport") (:file "src/operations")
               (:file "src/client") (:file "src/api"))
  :in-order-to ((asdf:test-op (asdf:test-op "cl-trixd-client/tests"))))

(asdf:defsystem "cl-trixd-client/evidence"
  :description "Offline task, audit and alert analysis"
  :depends-on ("cl-trixd-client")
  :components ((:file "src/evidence")))
(asdf:defsystem "cl-trixd-client/tests"
  :depends-on ("cl-trixd-client/evidence" "usocket" "cl+ssl" "sb-posix")
  :serial t
  :components ((:file "tests/transport") (:file "tests/evidence")
               (:file "tests/contract") (:file "tests/client"))
  :perform (asdf:test-op (op system)
             (declare (ignore op system))
             (uiop:symbol-call :cl-trixd-client :run-tests)))
