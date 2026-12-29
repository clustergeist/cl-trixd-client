(asdf:defsystem "cl-trixd-client"
  :description "Common Lisp client for the TrinityX daemon API"
  :version "0.2.0"
  :depends-on ("yason" "cl-ppcre" "quri" "cffi" "cl-base64" "ironclad" "sb-posix")
  :serial t
  :components ((:file "src/core") (:file "src/transport") (:file "src/operations")
               (:file "src/client") (:file "src/api") (:file "src/files")
               (:file "src/profiles") (:file "src/native"))
  :in-order-to ((asdf:test-op (asdf:test-op "cl-trixd-client/tests"))))

(asdf:defsystem "cl-trixd-client/broker"
  :depends-on ("cl-trixd-client" "clustergeist-broker/client")
  :components ((:file "src/broker"))
  :in-order-to ((asdf:test-op (asdf:test-op "cl-trixd-client/broker-tests"))))

(asdf:defsystem "cl-trixd-client/broker-tests"
  :depends-on ("cl-trixd-client/broker" "clustergeist-broker")
  :serial t
  :components ((:file "tests/broker") (:file "tests/broker-definition"))
  :perform (asdf:test-op (op system)
             (declare (ignore op system))
             (uiop:symbol-call :cl-trixd-client :run-broker-tests)
             (uiop:symbol-call :cl-trixd-client :run-broker-definition-tests)))
(asdf:defsystem "cl-trixd-client/tests"
  :depends-on ("cl-trixd-client" "usocket" "cl+ssl" "sb-posix")
  :serial t
  :components ((:file "tests/transport") (:file "tests/evidence-helpers") (:file "tests/evidence")
               (:file "tests/contract") (:file "tests/client") (:file "tests/files")
               (:file "tests/profiles") (:file "tests/sessions"))
  :perform (asdf:test-op (op system)
             (declare (ignore op system))
             (uiop:symbol-call :cl-trixd-client :run-tests)))
