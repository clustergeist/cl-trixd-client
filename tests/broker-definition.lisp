(in-package #:cl-trixd-client)

(defun run-broker-definition-tests ()
  ;; Exercise the shipped file with the broker's own parser and response policy.
  (let* ((path (asdf:system-relative-pathname "cl-trixd-client" "broker/trixd-v2.json"))
         (definition (clustergeist-broker::parse-definition (uiop:read-file-string path)))
         (deadline (+ (get-universal-time) 3600))
         (claims (clustergeist-broker::encode-json
                  (clustergeist-broker::obj "exp" (- deadline 2208988800))))
         (payload (string-right-trim "=" (clustergeist-broker::encode-base64
                                          (clustergeist-broker::utf8 claims))))
         (token (format nil "e30.~A.fixture" (substitute #\_ #\/ (substitute #\- #\+ payload))))
         (record (clustergeist-broker::obj "origin" "https://example.invalid" "ca" "/fixture-ca"
                                           "account" "reader" "secret" "fixture-password"))
         (marker "[REDACTED BY CLUSTERGEIST BROKER]"))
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
             (filter-body (target source &optional (headers '(("Content-Type" . "application/json"))))
               (multiple-value-bind (out body changed)
                   (clustergeist-broker::filter-response definition target headers
                                                        (clustergeist-broker::utf8 source))
                 (values (clustergeist-broker::text body) changed out)))
             (redacted (target source)
               (multiple-value-bind (body changed) (filter-body target source)
                 (assert changed)
                 (assert (search marker body))
                 (assert (not (search "fixture-sensitive" body))))))
      (multiple-value-bind (headers expiry result)
          (clustergeist-broker::authenticate record definition #'login)
        (assert (= deadline expiry))
        (assert (equal result token))
        (assert (equal headers (list (cons "Authorization" (format nil "Bearer ~A" token))))))
      (redacted "/api/v1/auth/token" "{\"token\":\"fixture-sensitive\",\"other\":1}")
      (redacted "/api/v1/luna/token" "{\"token\":\"fixture-sensitive\",\"other\":1}")
      (redacted "/api/v1/system/replication/table/principal"
                "{\"documents\":[{\"password_digest\":\"fixture-sensitive\"}]}")
      (redacted "/api/v1/luna/config/bmcsetup"
                "{\"config\":{\"bmcsetup\":{\"b1\":{\"password\":\"fixture-sensitive\"}}}}")
      (redacted "/api/v1/luna/config/redfishsetup"
                "{\"config\":{\"redfishsetup\":{\"r1\":{\"accounts\":[{\"password\":\"fixture-sensitive\"}]}}}}")
      ;; Luna profile._profile_with_files returns file records in an array.
      (redacted "/api/v1/luna/config/profiles"
                "{\"config\":{\"profiles\":{\"p1\":{\"files\":[{\"name\":\"f1\",\"content\":\"fixture-sensitive\"},{\"name\":\"f2\",\"content\":\"fixture-sensitive\"}]}}}}")
      ;; Boot uses the same files array; this selector does not itself extend
      ;; exact-path coverage to arbitrary profile names.
      (redacted "/api/v1/luna/config/profiles"
                "{\"profile\":{\"p1\":{\"files\":[{\"name\":\"f1\",\"content\":\"fixture-sensitive\"}]}}}")
      ;; Secret lists are arrays under name-keyed node/group objects; cluster
      ;; secrets are directly in an array (Luna secret.get_all_secrets).
      (dolist (path '("/api/v1/luna/config/secrets" "/api/v1/luna/config/secrets/cluster"))
        (redacted path "{\"config\":{\"secrets\":{\"node\":{\"n1\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"},{\"name\":\"s2\",\"content\":\"fixture-sensitive\"}]},\"group\":{\"g1\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"}]},\"cluster\":[{\"name\":\"s1\",\"content\":\"fixture-sensitive\"}]}}}"))
      ;; Luna's JSON text can be served as text/html by Flask.
      (multiple-value-bind (body changed)
          (filter-body "/api/v1/luna/config/secrets"
                       "{\"config\":{\"secrets\":{\"cluster\":[{\"content\":\"fixture-sensitive\"}]}}}"
                       '(("Content-Type" . "text/html; charset=utf-8")))
        (assert changed)
        (assert (search marker body))
        (assert (not (search "fixture-sensitive" body))))
      ;; Normalization covers these spellings; it does not cover arbitrary named routes.
      (redacted "/API/v1/auth/%74oken/?x=1" "{\"token\":\"fixture-sensitive\"}")
      (dolist (path '("/api/v1/luna/config/secrets/node/n1" "/api/v1/luna/config/bmcsetup/b1"
                      "/api/v1/luna/config/redfishsetup/r1" "/api/v1/luna/config/profiles/p1"
                      "/api/v1/luna/boot/profiles/p1" "/api/v1/auth/node/n1"))
        (let ((source "{\"token\":\"fixture-sensitive\"}"))
          (multiple-value-bind (body changed) (filter-body path source)
            (assert (equal source body))
            (assert (not changed)))))
      (multiple-value-bind (body changed headers)
          (filter-body "/api/v1/luna/boot" "plain boot output"
                       '(("Content-Type" . "text/plain") ("Set-Cookie" . "fixture-cookie")))
        (assert (equal body "plain boot output"))
        (assert changed)
        (assert (equal headers '(("Content-Type" . "text/plain")))))
      (assert (handler-case
                  (progn (filter-body "/api/v1/auth/token" "not-json") nil)
                (clustergeist-broker:broker-error (e)
                  (equal "filter_failed" (clustergeist-broker:broker-error-code e)))))
      (format t "~&Shipped broker definition tests passed.~%"))))
