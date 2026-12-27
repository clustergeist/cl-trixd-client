(in-package #:cl-trixd-client)

;; A fresh libcurl easy handle per call: no pooled connections, redirects,
;; subprocess arguments or retry on a stale socket. Use the OpenSSL backend
;; to require an exact DNS SAN before sending any HTTP data.
(cffi:define-foreign-library libcurl (t "libcurl.so.4"))
(defvar *curl-load-lock* (sb-thread:make-mutex))

(defun ensure-https-backend ()
  ;; Offline discovery and broker calls do not need a native HTTP library.
  (sb-thread:with-mutex (*curl-load-lock*)
    (unless (handler-case
                (progn
                  (unless (cffi:foreign-library-loaded-p 'libcurl)
                    (cffi:load-foreign-library 'libcurl))
                  (search " OpenSSL/3." (cffi:foreign-funcall "curl_version" :string)))
              (error () nil))
      (fail :transport))))

;; Synchronous callbacks run in the calling thread. Never unwind through C.
(defvar *curl-host*)
(defvar *curl-bytes*)

(cffi:defcallback require-dns-san :int ((easy :pointer) (context :pointer) (data :pointer))
  (declare (ignore easy data))
  (handler-case
      (let ((param (cffi:foreign-funcall "SSL_CTX_get0_param" :pointer context :pointer)))
        ;; X509_CHECK_FLAG_NEVER_CHECK_SUBJECT | X509_CHECK_FLAG_NO_WILDCARDS
        (cffi:foreign-funcall "X509_VERIFY_PARAM_set_hostflags" :pointer param :uint #x22 :void)
        (if (= 1 (cffi:foreign-funcall "X509_VERIFY_PARAM_set1_host" :pointer param
                                       :string *curl-host* :size 0 :int)) 0 60))
    (error () 60)))

(cffi:defcallback collect-body :size ((ptr :pointer) (size :size) (count :size) (data :pointer))
  (declare (ignore data))
  (handler-case
      (let ((n (the fixnum (* size count)))
            (bytes (the (vector (unsigned-byte 8)) *curl-bytes*)))
        (if (> (+ n (length bytes)) +max-bytes+)
            (progn (setf *curl-bytes* :oversized) 0)
            (dotimes (i n n)
              (vector-push-extend (cffi:mem-aref ptr :uint8 i) bytes))))
    (error () 0)))

(defun check-curl (code)
  (unless (zerop code)
    (fail (case code (28 :timeout) (63 :oversized) (otherwise :transport)))))

(defun curl-request (host port ca method path token body)
  (let ((*curl-host* host)
        (*curl-bytes* (make-array 4096 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
        (cffi:*default-foreign-encoding* :utf-8)
        (headers (cffi:null-pointer))
        (easy (cffi:foreign-funcall "curl_easy_init" :pointer)))
    (when (cffi:null-pointer-p easy) (fail :transport))
    (unwind-protect
         (flet ((header (text)
                  (let ((list (cffi:foreign-funcall "curl_slist_append" :pointer headers :string text :pointer)))
                    (when (cffi:null-pointer-p list) (fail :transport))
                    (setf headers list))))
           ;; Stable CURLOPT identifiers from curl/curl.h.
           (macrolet ((option (id type value)
                        `(check-curl (cffi:foreign-funcall "curl_easy_setopt" :pointer easy
                                                          :int ,id ,type ,value :int))))
             (option 10002 :string (format nil "https://~A:~D~A" host port path))
             (option 10004 :string "")                ; PROXY, ignore environment
             (option 10065 :string ca)                ; CAINFO
             (option 10097 :pointer (cffi:null-pointer)) ; CAPATH, no system CA directory
             (option 20108 :pointer (cffi:callback require-dns-san)) ; SSL_CTX_FUNCTION
             (option 99 :long 1)                      ; NOSIGNAL
             (option 78 :long 10)                     ; CONNECTTIMEOUT
             (option 13 :long 30)                     ; TIMEOUT
             (option 84 :long 2)                      ; HTTP_VERSION_1_1
             (option 114 :long +max-bytes+)           ; MAXFILESIZE
             (option 20011 :pointer (cffi:callback collect-body)) ; WRITEFUNCTION
             (option 10036 :string (symbol-name method)) ; CUSTOMREQUEST
             (header "Cache-Control: no-store")
             (when token (header (concatenate 'string "Authorization: Bearer " token)))
             (when body
               (header "Expect:")
               (header "Content-Type: application/json")
               (option 10165 :string body))           ; COPYPOSTFIELDS
             (option 10023 :pointer headers))         ; HTTPHEADER
           (let ((code (cffi:foreign-funcall "curl_easy_perform" :pointer easy :int)))
             (when (eq *curl-bytes* :oversized) (fail :oversized))
             (check-curl code))
           (cffi:with-foreign-object (status :long)
             (check-curl (cffi:foreign-funcall "curl_easy_getinfo" :pointer easy
                                               :int #x200002 :pointer status :int)) ; RESPONSE_CODE
             (values (cffi:mem-ref status :long)
                     (sb-ext:octets-to-string *curl-bytes* :external-format :utf-8))))
      (cffi:foreign-funcall "curl_easy_cleanup" :pointer easy :void)
      (cffi:foreign-funcall "curl_slist_free_all" :pointer headers :void))))

(defun controller-name-p (controller)
  (and (stringp controller) (<= 1 (length controller) 253)
       ;; libcurl accepts hexadecimal IPv4 spellings too.
       (not (cl-ppcre:scan "(?i)\\A(?:0x[0-9a-f]+|[0-9]+)(?:\\.(?:0x[0-9a-f]+|[0-9]+))*\\z" controller))
       (every (lambda (label) (cl-ppcre:scan "\\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\z" label))
              (uiop:split-string controller :separator "."))))

(defun make-https-transport (controller port ca-file)
  (unless (and (typep port '(integer 1 65535)) (/= port 7071)
               (or (stringp ca-file) (pathnamep ca-file))
               (not (find #\Nul (namestring ca-file))) (uiop:absolute-pathname-p ca-file)
               (controller-name-p controller))
    (fail :invalid-profile))
  (ensure-https-backend)
  (let ((host (copy-seq controller)) (ca (copy-seq (namestring ca-file))))
    (lambda (method path &key token body)
      (unless (and (member method '(:get :post :put :patch :delete))
                   (stringp path) (cl-ppcre:scan "\\A/api/v1/[!-~]+\\z" path)
                   (not (find #\# path))
                   (not (cl-ppcre:scan "/\\.{1,2}(?:/|\\?|\\z)" path)))
        (fail :invalid-path))
      (unless (or (null token) (and (stringp token) (<= 1 (length token) 16384)
                                    (cl-ppcre:scan "\\A[A-Za-z0-9_.-]+\\z" token)))
        (fail :credentials))
      (unless (or (null body) (and (stringp body) (not (find #\Nul body)))) (fail :invalid-arguments))
      (handler-case (curl-request host port ca method path token body)
        (client-error (c) (error c))
        (error () (fail :transport))))))
