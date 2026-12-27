(in-package #:cl-trixd-client)

(defun broker-failure-kind (code)
  ;; Never echo or intern arbitrary wire error codes. Socket failures can
  ;; occur after submission, even when classified as unavailable.
  (cond ((equal code "locked") :broker-locked)
        ((equal code "auth_failed") :broker-authentication)
        ((member code '("busy" "unavailable" "socket-error") :test #'equal)
         :broker-unavailable)
        ((member code '("unsafe_response" "filter_failed") :test #'equal)
         :broker-filtered)
        ((member code '("transport-error" "upstream-timeout" "socket-timeout"
                        "truncated-frame" "invalid-frame" "invalid-reply") :test #'equal)
         :broker-transport)
        (t :broker-error)))

(defun broker-adapter (&key (send #'clustergeist-broker:request))
  "Return a LOAD-SETTINGS :BROKER callback. SEND is the trusted wire transport.
The broker owns authentication. No failure implies that a write is safe to retry."
  (let ((call (clustergeist-integrations:make-trixd-call
               "/run/clustergeist-broker/broker.sock" :send send)))
    (lambda (profile operation arguments)
      (handler-case (funcall call profile operation arguments)
        (client-error (condition) (error condition)) ; Preserve upstream HTTP status.
        (clustergeist-integrations:filtered-response () (fail :broker-filtered))
        (clustergeist-broker:broker-error (condition)
          (fail (broker-failure-kind (clustergeist-broker:broker-error-code condition))))
        (error () (fail :broker-transport))))))
