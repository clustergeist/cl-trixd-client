(in-package #:cl-trixd-client)

(defun run-broker-definition-tests ()
  ;; Exercise the shipped file with the broker's own parser and response policy.
  (let* ((path (asdf:system-relative-pathname "cl-trixd-client" "broker/trixd-v3.json"))
         (definition (clustergeist-broker::parse-definition (uiop:read-file-string path)))
         (deadline (+ (get-universal-time) 3600))
         (claims (clustergeist-broker::encode-json
                  (clustergeist-broker::obj "exp" (- deadline 2208988800))))
         (payload (string-right-trim "=" (clustergeist-broker::encode-base64
                                          (clustergeist-broker::utf8 claims))))
         (token (format nil "e30.~A.fixture" (substitute #\_ #\/ (substitute #\- #\+ payload))))
         (record (clustergeist-broker::obj "origin" "https://example.invalid" "ca" "/fixture-ca"
                                           "account" "reader" "secret" "fixture-password"))
         (marker "__REDACTED_BY_CLUSTERGEIST_BROKER__"))
    (labels ((login (origin ca method target headers body auth)
               (declare (ignore origin ca))
               (assert (and (equal method "POST") (equal target "/api/v1/auth/token")
                            (equal headers '(("Content-Type" . "application/json"))) (null auth)))
               (let ((data (clustergeist-broker::decode-json (clustergeist-broker::text body))))
                 (assert (= 2 (hash-table-count data)))
                 (assert (equal "reader" (clustergeist-broker::getv data "username")))
                 (assert (equal "fixture-password" (clustergeist-broker::getv data "password"))))
               (values 201 nil (clustergeist-broker::utf8
                                (clustergeist-broker::encode-json
                                 (clustergeist-broker::obj "token" token)))))
             (filter-body (source &optional (headers '(("Content-Type" . "application/json")))
                                           (comparison-values nil))
               (multiple-value-bind (out body changed)
                   (clustergeist-broker::filter-response definition headers
                                                        (clustergeist-broker::utf8 source)
                                                        comparison-values)
                 (values (clustergeist-broker::text body) changed out)))
             (redacted (source)
               (multiple-value-bind (body changed) (filter-body source)
                 (assert changed)
                 (assert (search marker body))
                 (assert (not (search "fixture-sensitive" body))))))
      (multiple-value-bind (headers expiry result)
          (clustergeist-broker::authenticate record definition #'login)
        (assert (= deadline expiry))
        (assert (equal result token))
        (assert (equal headers (list (cons "Authorization" (format nil "Bearer ~A" token))))))
      (redacted "{\"token\":\"fixture-sensitive\",\"other\":1}")
      (redacted "{\"documents\":[{\"password_digest\":\"fixture-sensitive\"}]}")
      (redacted "{\"config\":{\"bmcsetup\":{\"b1\":{\"password\":\"fixture-sensitive\"}}}}")
      (redacted "{\"config\":{\"redfishsetup\":{\"r1\":{\"accounts\":[{\"password\":\"fixture-sensitive\"}]}}}}")
      ;; Luna profile files use arrays in both response wrappers.
      (redacted "{\"config\":{\"profiles\":{\"p1\":{\"files\":[{\"name\":\"f1\",\"content\":\"fixture-sensitive\"}]}}}}")
      (redacted "{\"profile\":{\"p1\":{\"files\":[{\"name\":\"f1\",\"content\":\"fixture-sensitive\"}]}}}")
      ;; Node and group secrets are arrays under name keys, cluster secrets an array.
      (redacted "{\"config\":{\"secrets\":{\"node\":{\"n1\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"},{\"name\":\"s2\",\"content\":\"fixture-sensitive\"}]},\"group\":{\"g1\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"}]},\"cluster\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"}]}}}")
      ;; Luna's JSON text can be served as text/html by Flask.
      (multiple-value-bind (body changed)
          (filter-body
                       "{\"config\":{\"secrets\":{\"cluster\":[{\"content\":\"fixture-sensitive\"}]}}}"
                       '(("Content-Type" . "text/html; charset=utf-8")))
        (assert changed)
        (assert (search marker body))
        (assert (not (search "fixture-sensitive" body))))
      ;; Issued token values are removed from other strings and headers too.
      (multiple-value-bind (body changed headers)
          (filter-body "{\"token\":\"issued-fixture\",\"echo\":\"prefix issued-fixture suffix\"}"
                       '(("Content-Type" . "application/json") ("X-Echo" . "issued-fixture")))
        (assert changed)
        (assert (not (search "issued-fixture" body)))
        (assert (not (search "issued-fixture" (cdr (assoc "X-Echo" headers :test #'string-equal))))))
      (multiple-value-bind (body changed headers)
          (filter-body "plain boot output"
                       '(("Content-Type" . "text/plain") ("Set-Cookie" . "fixture-cookie")))
        (assert (equal body "plain boot output"))
        (assert changed)
        (assert (equal headers '(("Content-Type" . "text/plain")))))
      ;; Non-JSON plaintext without an echo passes; an unsafe secret echo fails closed.
      (assert (handler-case
                  (progn (filter-body "fixture-password"
                                      '(("Content-Type" . "text/plain")) '("fixture-password")) nil)
                (clustergeist-broker:broker-error (e)
                  (equal "filter_failed" (clustergeist-broker:broker-error-code e)))))
      (format t "~&Shipped broker definition tests passed.~%"))))
