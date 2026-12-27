(defpackage #:cl-trixd-client
  (:nicknames #:trixd-client #:trixd)
  (:use #:cl)
  (:export #:make-client #:make-broker-client #:broker-client-p #:logout
           #:load-settings #:reload-settings #:close-settings #:profile-status
           #:profile-login #:profile-logout #:profile-invoke
           #:broker-authentication-not-implemented #:broker-adapter
           #:invalid-ini #:invalid-ini-line
           #:invoke #:operations #:describe-operation #:allowed-p
           #:check-contract #:client-error #:error-kind #:http-status
           #:decode #:encode #:object))
(in-package #:cl-trixd-client)

(defconstant +max-bytes+ 8388608)

(define-condition client-error (error)
  ((kind :reader error-kind :initarg :kind)
   (status :reader http-status :initarg :status :initform nil))
  (:report (lambda (c s) (format s "trixd: ~A~@[ (HTTP ~D)~]" (error-kind c) (http-status c)))))

(defun fail (kind &optional status)
  (error 'client-error :kind kind :status status))

(defun object (&rest fields)
  (loop with table = (make-hash-table :test 'equal)
        for (key value) on fields by #'cddr do (setf (gethash key table) value)
        finally (return table)))

(defun field (data &rest keys)
  (reduce (lambda (obj key) (and (hash-table-p obj) (gethash key obj))) keys :initial-value data))
(defun encode (value)
  (with-output-to-string (out) (yason:encode value out)))

(defun utf8-size (text)
  (length (sb-ext:string-to-octets text :external-format :utf-8)))

;; Bound recursion and numeric tokens before entering the JSON reader. Reject
;; trailing commas and unquoted keys accepted by some Yason releases.
(defun check-tokens (text)
  (loop with depth = 0 with quoted = nil with escape = nil with last = nil
        with start = nil
        for i from 0 to (length text)
        for c = (if (= i (length text)) #\Space (char text i))
        for whitespace = (member c '(#\Space #\Tab #\Newline #\Return))
        for delimiter = (find c "{}[],:\"") do
          (when (and start (or whitespace delimiter))
            (unless (and (<= (- i start) 64)
                         (cl-ppcre:scan "\\A(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)\\z"
                                        (subseq text start i)))
              (fail :malformed))
            (setf start nil))
          (cond (quoted (when (< (char-code c) 32) (fail :malformed))
                        (cond (escape (setf escape nil))
                              ((char= c #\\) (setf escape t))
                              ((char= c #\") (setf quoted nil))))
                ((not whitespace)
                 (when (or (and (eql last #\,) (find c "}]"))
                           (and (eql last #\{) (not (find c "\"}")))
                           (and (char= c #\:) (not (eql last #\"))))
                   (fail :malformed))
                 (cond ((find c "[{") (when (> (incf depth) 48) (fail :malformed)))
                       ((find c "]}") (decf depth))
                       ((char= c #\") (setf quoted t))
                       ((not delimiter) (unless start (setf start i))))
                 (setf last c)))
        finally (when (or quoted (/= depth 0)) (fail :malformed))))

(defun decode (text)
  (unless (stringp text) (fail :malformed))
  (when (or (> (length text) +max-bytes+) (> (utf8-size text) +max-bytes+))
    (fail :oversized))
  (check-tokens text)
  (handler-case
      (with-input-from-string (in text)
        (let ((*read-eval* nil) (*read-default-float-format* 'double-float)
              (yason:*parse-json-booleans-as-symbols* t)
              (yason:*parse-json-arrays-as-vectors* t)
              (yason:*parse-json-null-as-keyword* t)
              (yason:*parse-object-as* :hash-table)
              (yason:*parse-object-key-fn* #'identity))
          (prog1 (yason:parse in)
            (when (peek-char t in nil) (fail :malformed)))))
    (error () (fail :malformed))))

(defun json-array-p (value) (and (vectorp value) (not (stringp value))))

(defun safe-data (value &optional reject)
  "Strip common secret fields from results. Reject them in broker and configured requests."
  (labels ((sensitive () (when reject (fail :credentials)) "[redacted]")
           (visit (v)
             (typecase v
               (hash-table
                (let ((out (object)))
                  (maphash (lambda (key item)
                             (unless (stringp key) (fail :malformed))
                             (if (cl-ppcre:scan "(?i)password|passwd|secret|token|authorization|cookie|api[-_]?key|private[-_]?key|credential|tpm_sha256" key)
                                 (sensitive)
                                (setf (gethash (if reject (copy-seq key) key) out) (visit item)))) v)
                  out))
               (string (if (cl-ppcre:scan "(?i)bearer\\s|eyJ[\\w-]+\\.|(password|token|secret|authorization|api[-_]?key)\\s*[:=]|-----BEGIN .*KEY" v)
                           (sensitive) (if reject (copy-seq v) v)))
               (vector (map 'vector #'visit v))
               ;; Only JSON scalars may bypass traversal. In particular a Lisp
               ;; list could otherwise encode an unchecked nested JSON array.
               (otherwise
                (when (and reject (not (or (integerp v) (floatp v)
                                           (member v (list t :null yason:true yason:false)))))
                  (fail :invalid-arguments))
                v))))
    (visit value)))
