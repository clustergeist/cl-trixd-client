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

(defun broker-response-body (op headers bytes)
  "Decode JSON and preserve forwarded UTF-8 text. Binary responses are unsupported."
  (let* ((forward (equal "forward" (endpoint-access op)))
         (text (sb-ext:octets-to-string bytes :external-format :utf-8))
         (content-type (cdr (assoc "Content-Type" headers :test #'string-equal)))
         (media-type (and content-type
                          (string-downcase
                           (string-trim '(#\Space #\Tab)
                                        (subseq content-type 0 (position #\; content-type))))))
         (json-p (and media-type (or (member media-type '("application/json" "text/json") :test #'equal)
                                     (uiop:string-suffix-p media-type "+json")))))
    (cond ((and forward (zerop (length bytes))) :null)
          ((or (not forward) json-p) (decode text))
          (media-type text)
          (t (handler-case (decode text) (client-error () text))))))

(defun broker-adapter (&key (socket-path "/run/clustergeist-broker/broker.sock")
                            verify-peer (send #'clustergeist-broker:request))
  "Return a broker callback. SEND is the trusted broker wire transport.
The optional fourth callback argument is an alist of body-secret references.
Return the response, filtered flag and upstream status as multiple values."
  (lambda (profile operation arguments &optional body-secrets)
    (let* ((op (lookup operation))
           (method (symbol-name (endpoint-method op)))
           (write-p (not (member method '("GET" "HEAD") :test #'equal))))
      (multiple-value-bind (path json) (request-parts op arguments body-secrets)
        (multiple-value-bind (status headers bytes filtered-p)
            (handler-case
                (apply send socket-path profile method path
                       (append (list :headers (when json '(("Content-Type" . "application/json")))
                                     :body (when json (sb-ext:string-to-octets json :external-format :utf-8))
                                     :verify-peer verify-peer)
                               (when body-secrets (list :body-secrets body-secrets))))
              (clustergeist-broker:broker-error (condition)
                (let ((code (clustergeist-broker:broker-error-code condition)))
                  (fail (if (and write-p
                                 (not (member code '("invalid-request" "invalid-origin" "invalid-profile"
                                                     "conflicting-header" "busy" "auth_failed") :test #'equal)))
                            :broker-ambiguous-write
                            (broker-failure-kind code)))))
              (error () (fail (if write-p :broker-ambiguous-write :broker-transport))))
          (unless (typep status '(integer 100 599))
            (fail (if write-p :broker-ambiguous-write :broker-transport)))
          (unless (or (= status (endpoint-status op))
                      (and (equal "forward" (endpoint-access op)) (<= 200 status 299)))
          (fail (if (and write-p (or (= status 408) (<= 500 status 599)
                                     (<= 200 status 299)))
                    :broker-ambiguous-write
                    (case status
                      (401 :authentication) (403 :denied)
                      (404 (if (equal "services-request" operation) :unknown-completion :missing-route))
                      ((408 504) :timeout) (502 :invalid-upstream) (503 :unavailable) (otherwise :http)))
                  status))
          (values (if (= status 204) :null
                      (handler-case (broker-response-body op headers bytes)
                        (error () (fail (if write-p :broker-ambiguous-write :malformed) status))))
                  filtered-p status))))))
