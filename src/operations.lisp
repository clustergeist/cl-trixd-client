(in-package #:cl-trixd-client)

(defparameter *revision* "1.0.1795686929")
(defparameter *digest* "f2d8ef9e1e3ad67d893182728c7cd1aefdd532a78b406058c655b1417c34b3cb")

(defun check-contract (file &optional (revision *revision*))
  "Verify a local snapshot against the compiled revision and byte digest."
  (unless (and (equal revision *revision*)
               (handler-case
                   (equal *digest* (ironclad:byte-array-to-hex-string (ironclad:digest-file :sha256 file)))
                 (error () nil)))
    (fail :contract-drift))
  t)

(defstruct endpoint name method path family access status response parameters query nullable-query body)
(defvar *operations* nil)

(defun lookup (name)
  (or (find name *operations* :key #'endpoint-name :test #'equal)
      (fail :unsupported-operation)))

(defun operations (&optional family)
  "List the exported operation names, optionally for one API family."
  (loop for op in (reverse *operations*)
        when (or (null family) (equal family (endpoint-family op)))
          collect (copy-seq (endpoint-name op))))

(defun describe-operation (name)
  "Describe an endpoint without credentials or a network connection."
  (let* ((op (lookup name)) (body (object)))
    (loop for (key type mode items pattern) in (endpoint-body op) do
      (setf (gethash key body)
            (format nil "~A~@[ of ~A~] (~(~A~))~@[ ~A~]" type
                    (if (consp items) (format nil "object {~{~A~^, ~}}" (mapcar #'first items)) items)
                    mode pattern)))
    (decode (encode
             (object "operation" name "family" (endpoint-family op)
                     "method" (symbol-name (endpoint-method op)) "path" (endpoint-path op)
                     "access" (endpoint-access op) "status" (endpoint-status op)
                     "parameters" (coerce (endpoint-parameters op) 'vector)
                     "query" (coerce (endpoint-query op) 'vector)
                     "nullable_query" (coerce (endpoint-nullable-query op) 'vector) "body" body)))))

(defmacro define-endpoint (name method path access &key (status 200) response query nullable-query body)
  ;; One definition supplies the public function and the broker's closed dispatch table.
  (let* ((id (string-downcase name)) (segments (uiop:split-string path :separator "/"))
         (params (loop for part in segments when (uiop:string-prefix-p "{" part)
                         collect (string-trim "{}" part)))
         (forward (equal access "forward"))
         (keys (append params query (when forward '("query" "body")) (mapcar #'first body)))
         (vars (loop for key in keys collect (intern (substitute #\- #\_ (string-upcase key))))))
    `(progn
       (defun ,name (client ,@(when keys `(&key ,@vars)))
         ,(format nil "~A ~A (~A)." method path access)
         (let ((args (object ,@(when body '("body" (object))))))
           ,@(loop for key in keys for var in vars
                   for target = (if (assoc key body :test #'equal) '(gethash "body" args) 'args)
                   collect `(when ,var (setf (gethash ,key ,target) ,var)))
           (invoke client ,id args)))
       (export ',name (find-package :cl-trixd-client))
       (push (make-endpoint :name ,id :method ,method :path ,path :family ,(fourth segments)
                            :access ,access :status ,status :response ,response :parameters ',params
                            :query ',query :nullable-query ',nullable-query :body ',body) *operations*))))

(defun invalid () (fail :invalid-arguments))

;; Locations are keyed by container identity and member, never by field name.
(defvar *secret-locations* nil)

(defun secret-location-p (container key)
  (member key (gethash container *secret-locations*) :test #'equal))

(defun pointer-token (token)
  (with-output-to-string (out)
    (loop for i from 0 below (length token) for c = (char token i) do
      (if (char= c #\~)
          (progn (incf i)
                 (when (>= i (length token)) (invalid))
                 (write-char (case (char token i) (#\0 #\~) (#\1 #\/) (otherwise (invalid))) out))
          (write-char c out)))))

(defun secret-locations (body references)
  (let ((locations (make-hash-table :test #'eq)) (seen (make-hash-table :test #'equal)))
    (unless (handler-case (integerp (list-length references)) (type-error () nil)) (invalid))
    (dolist (reference references)
      (unless (and (consp reference) (stringp (car reference)) (stringp (cdr reference))
                   (plusp (length (cdr reference))) (plusp (length (car reference)))
                   (char= #\/ (char (car reference) 0)) (not (gethash (car reference) seen)))
        (invalid))
      (setf (gethash (car reference) seen) t)
      (let* ((node body) (tail (subseq (car reference) 1))
             (tokens (mapcar #'pointer-token (if (zerop (length tail)) (list "")
                                                (uiop:split-string tail :separator "/")))))
        (loop for tail on tokens for token = (car tail) for last = (null (cdr tail)) do
          (let* ((key (cond ((hash-table-p node) token)
                            ((json-array-p node)
                             (unless (cl-ppcre:scan "\\A(0|[1-9][0-9]*)\\z" token) (invalid))
                             (parse-integer token))
                            (t (invalid))))
                 (value (cond ((hash-table-p node)
                               (multiple-value-bind (v present) (gethash key node)
                                 (unless present (invalid)) v))
                              ((and (json-array-p node) (< key (length node))) (aref node key))
                              (t (invalid)))))
            (if last
                (progn (unless (eq value :null) (invalid))
                       (push key (gethash node locations)))
                (setf node value))))))
    locations))

(defun json-type-p (value type &optional items)
  (cond ((equal type "string") (stringp value))
        ((equal type "integer") (integerp value))
        ((equal type "boolean") (member value (list yason:true yason:false t)))
        ((equal type "object") (hash-table-p value))
        ((equal type "array") (and (json-array-p value)
                                   (cond ((consp items)
                                          (loop for item across value do (validate-body items item))
                                          t)
                                          (items (loop for v across value for i from 0 always
                                                   (or (and (eq v :null) *secret-locations*
                                                            (secret-location-p value i) (equal items "string"))
                                                       (json-type-p v items))))
                                         (t t))))))

(defun matches-pattern-p (pattern value)
  ;; PPCRE also matches $ before a final newline. Keep prefix-only patterns partial.
  (multiple-value-bind (start end) (cl-ppcre:scan pattern value)
    (and start (or (not (uiop:string-suffix-p pattern "$")) (= end (length value))))))

(defun validate-body (fields body)
  (unless (hash-table-p body) (invalid))
  (loop for key being the hash-keys of body unless (assoc key fields :test #'equal) do (invalid))
  (loop for (key type mode items pattern) in fields do
    (multiple-value-bind (value supplied) (gethash key body)
      (unless (cond ((not supplied) (not (eq mode :required)))
                    ((eq value :null) (or (eq mode :nullable)
                                          (and *secret-locations* (equal type "string")
                                               (secret-location-p body key))))
                    (t (and (json-type-p value type items)
                            (or (null pattern) (matches-pattern-p pattern value)))))
        (invalid)))))

(defun path-value (key value)
  (unless (and (stringp value) (<= 1 (length value) 4096)) (invalid))
  (let ((parts (if (equal key "rest") (uiop:split-string value :separator "/") (list value))))
    (dolist (part parts)
      (when (or (member part '("" "." "..") :test #'equal)
                (some (lambda (c) (or (not (graphic-char-p c)) (find c "/\\?#%"))) part))
        (invalid)))
    (format nil "~{~A~^/~}" (mapcar #'quri:url-encode parts))))

(defun query-pair (key value forward)
  (unless (and (stringp key) (plusp (length key))
               (cond (forward (or (stringp value) (integerp value)))
                     ((equal key "limit") (typep value '(integer 1 1000)))
                     ((equal key "state") (member value '("" "queued" "running" "done" "failed") :test #'equal))
                     ((equal key "outcome") (member value '("" "granted" "refused") :test #'equal))
                     (t (stringp value)))) (invalid))
  (format nil "~A=~A" (quri:url-encode key) (quri:url-encode (princ-to-string value))))

(defun request-parts (op args &optional references)
  (unless (hash-table-p args) (invalid))
  ;; Null in an optional query means omission, for both HTTPS and the broker.
  ;; Copy only the top level and leave caller-owned arguments untouched.
  (when (endpoint-nullable-query op)
    (let ((normalized (object)))
      (loop for key being the hash-keys of args using (hash-value value)
            unless (and (eq value :null) (member key (endpoint-nullable-query op) :test #'equal))
              do (setf (gethash key normalized) value))
      (setf args normalized)))
  (let* ((forward (equal (endpoint-access op) "forward"))
         (fields (endpoint-body op)) (body (field args "body"))
         (query (if forward (gethash "query" args (object)) args))
         (keys (if forward (and (hash-table-p query) (loop for k being the hash-keys of query collect k))
                   (endpoint-query op))))
    (unless (hash-table-p query) (invalid))
    (loop for k being the hash-keys of args
          unless (or (member k (endpoint-parameters op) :test #'equal)
                     (member k (endpoint-query op) :test #'equal)
                     (and fields (equal k "body"))
                     (and forward (member k '("query" "body") :test #'equal))) do (invalid))
    (let ((*secret-locations* (when references (secret-locations body references))))
      (when fields (validate-body fields body)))
    (let* ((parts (loop for part in (uiop:split-string (endpoint-path op) :separator "/")
                        for key = (string-trim "{}" part)
                        collect (if (equal key part) part (path-value key (field args key)))))
           (pairs (loop for key in keys when (nth-value 1 (gethash key query))
                        collect (query-pair key (gethash key query) forward)))
           (path (format nil "~{~A~^/~}~@[?~{~A~^&~}~]" parts pairs))
           (json (when body (encode body))))
      (when (or (> (length path) 65536) (and json (> (utf8-size json) +max-bytes+))) (fail :oversized))
      (values path json args))))
