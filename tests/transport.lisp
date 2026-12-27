(in-package #:cl-trixd-client)

(defmacro without-file-open ((path) &body body)
  ;; Linux queues IN_OPEN on the watched inode even if the caller closes
  ;; immediately. Watch a usable file, not a deliberately broken fixture.
  (let ((fd (gensym)))
    `(let ((,fd (cffi:foreign-funcall "inotify_init1" :int 0 :int)))
       (assert (not (minusp ,fd)))
       (unwind-protect
            (progn
              (assert (not (minusp (cffi:foreign-funcall "inotify_add_watch"
                                                         :int ,fd :string (namestring ,path)
                                                         :uint #x20 :int))))
              (multiple-value-prog1 (progn ,@body)
                (assert (not (sb-sys:wait-until-fd-usable ,fd :input 0 nil)))))
         (sb-posix:close ,fd)))))

(defun tls-fixture (dir name san)
  (let ((cert (namestring (merge-pathnames (concatenate 'string name ".pem") dir)))
        (key (namestring (merge-pathnames (concatenate 'string name ".key") dir))))
    (uiop:run-program
     `("openssl" "req" "-newkey" "rsa:2048" "-nodes" "-x509" "-days" "1" "-subj" "/CN=localhost"
       ,@(when san (list "-addext" (concatenate 'string "subjectAltName=DNS:" san)))
       "-keyout" ,key "-out" ,cert) :error-output nil)
    (list cert key)))

(defun serve-once (listener certificate response body)
  (handler-case
      (sb-ext:with-timeout 8
        (let ((socket (usocket:socket-accept listener :element-type '(unsigned-byte 8))))
          (unwind-protect
               (with-open-stream (stream (cl+ssl:make-ssl-server-stream
                                          (usocket:socket-stream socket)
                                          :certificate (first certificate) :key (second certificate)))
                 ;; A rejected certificate must never receive an HTTP request.
                 (unless response (return-from serve-once (if (read-byte stream nil) :leak :rejected)))
                 (let* ((crlf (coerce '(#\Return #\Newline) 'string))
                        (headers (with-output-to-string (s)
                                   (loop for line = (with-output-to-string (line)
                                                      (loop for byte = (read-byte stream) until (= 10 byte)
                                                            do (write-char (code-char byte) line)))
                                         until (= 1 (length line)) do (write-line line s)))))
                   (when body
                     (assert (search "Content-Type: application/json" headers))
                     (loop for byte across (sb-ext:string-to-octets body :external-format :utf-8)
                           do (assert (= byte (read-byte stream)))))
                   (when (functionp response)
                     (setf response (funcall response headers)))
                   (unless (eq response :disconnect)
                     (dolist (line response)
                       (write-sequence (sb-ext:string-to-octets line :external-format :utf-8) stream)
                       (write-sequence (sb-ext:string-to-octets crlf) stream))
                     (finish-output stream))
                   headers))
            (usocket:socket-close socket))))
    (sb-ext:timeout () :timeout)
    (error (e) (if response (type-of e) :rejected))))

(defun test-transport ()
  (flet ((invalid (host port ca)
           (assert (eq :invalid-profile
                       (handler-case (make-https-transport host port ca)
                         (client-error (e) (error-kind e)))))))
    (dolist (host '("http://localhost" "a@b" "localhost:7070" "127.0.0.1" "0x7f000001"))
      (invalid host 7070 "/unused"))
    (invalid "localhost" 7071 "/unused")
    (invalid "localhost" 7070 "relative"))
  (let ((transport (make-https-transport "localhost" 7070 "/unused")))
    (dolist (path '("//other/api/v1/read" "/api/v1/../other" "/api/v1/a b"))
      (assert (eq :invalid-path (handler-case (funcall transport :get path)
                                  (client-error (e) (error-kind e))))))
    (assert (eq :credentials (handler-case (funcall transport :get "/api/v1/test" :token (string #\Return))
                               (client-error (e) (error-kind e))))))
  (let ((dir (uiop:ensure-directory-pathname (sb-posix:mkdtemp (copy-seq "/tmp/trixd-tls-XXXXXX")))))
    (unwind-protect
         (let* ((good (tls-fixture dir "good" "localhost"))
                (other (tls-fixture dir "other" "different.invalid"))
                (cn-only (tls-fixture dir "legacy" nil))
                (json "{\"test\":\"λ\"}"))
           (flet ((exchange (certificate ca response expected &optional body)
                    (let* ((listener (usocket:socket-listen "127.0.0.1" 0))
                           (transport (make-https-transport "localhost" (usocket:get-local-port listener) (first ca))))
                      (unwind-protect
                           (let* ((server (sb-thread:make-thread #'serve-once
                                            :arguments (list listener certificate response body)))
                                  (result (handler-case
                                              (multiple-value-list
                                               (funcall transport (if body :patch :get)
                                                        "/api/v1/test?a=x%20y" :token "synthetic" :body body))
                                            (client-error (e) (error-kind e))))
                                  (wire (sb-thread:join-thread server)))
                             (assert (equal expected result))
                             (assert (not (usocket:wait-for-input listener :timeout 0 :ready-only t)))
                             (if response
                                 (progn
                                   (assert (search (if body "PATCH" "GET") wire))
                                   (assert (search " /api/v1/test?a=x%20y HTTP/1.1" wire))
                                   (assert (search "Authorization: Bearer synthetic" wire)))
                                 (assert (eq :rejected wire))))
                        (usocket:socket-close listener)))))
             (exchange good good '("HTTP/1.1 200 OK" "Transfer-Encoding: chunked" "" "2" "λ" "0" "")
                       '(200 "λ") json)
             (exchange good good '("HTTP/1.1 307 Redirect" "Location: /elsewhere" "Content-Length: 0" "")
                       '(307 ""))
             (exchange good good '("HTTP/1.1 401 Unauthorized" "Content-Length: 2" "" "{}") '(401 "{}"))
             (exchange good good `("HTTP/1.1 200 OK" ,(format nil "Content-Length: ~D" (1+ +max-bytes+)) "")
                       :oversized)
             (exchange good good :disconnect :transport json)
             (exchange good other nil :transport)
             (exchange other other nil :transport)
             (exchange cn-only cn-only nil :transport)
             t))
      (uiop:delete-directory-tree dir :validate t))))
