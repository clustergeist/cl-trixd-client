(in-package #:cl-trixd-client)

;; Linux openat flags. Each component is opened relative to the previously
;; verified descriptor, so renames cannot redirect the remainder of the walk.
(cffi:defcfun ("openat" %openat) :int (dirfd :int) (name :string) (flags :int))
(defconstant +open-directory+ #x10000)
(defconstant +open-nofollow+ #x20000)
(defconstant +open-cloexec+ #x80000)
(defconstant +private-text-limit+ 65536)

(defun checked-openat (dir name directory)
  (let ((fd (%openat dir name (logior +open-nofollow+ +open-cloexec+ #x800
                                      (if directory +open-directory+ 0)))))
    (when (minusp fd) (fail :unsafe-file))
    fd))

(defun check-file-descriptor (fd directory private)
  (let* ((stat (sb-posix:fstat fd)) (mode (sb-posix:stat-mode stat))
         (owner (sb-posix:stat-uid stat)) (uid (sb-posix:geteuid)))
    (unless (and (= (logand mode #o170000) (if directory #o040000 #o100000))
                 (if private (= owner uid) (or (= owner uid) (zerop owner)))
                 (zerop (logand mode (if private #o7077 #o7022)))
                 (if directory (or (not private) (= (logand mode #o777) #o700))
                     (member (logand mode #o777) '(#o400 #o600))))
      (fail :unsafe-file))))

(defun private-path-components (path)
  (let ((name (namestring (pathname path))))
    (unless (and (> (length name) 1) (char= (char name 0) #\/)
                 (not (find #\Null name))) (fail :unsafe-file))
    (let ((parts (remove "" (uiop:split-string name :separator "/") :test #'equal)))
      (unless (and parts (every (lambda (p) (not (member p '("." "..") :test #'equal))) parts))
        (fail :unsafe-file))
      parts)))

(defun read-private-text (pathname &optional private-parent)
  "Read a bounded UTF-8 regular file through a no-symlink descriptor walk."
  (handler-case
      (let ((parts (private-path-components pathname)) (dir nil) (fd nil))
        (unwind-protect
             (progn
               (setf dir (checked-openat -100 "/" t))
               (check-file-descriptor dir t (and private-parent (null (rest parts))))
               (loop for tail on (butlast parts)
                     for component = (car tail)
                     for final-parent = (null (cdr tail))
                     do (let ((next (checked-openat dir component t)))
                          (unwind-protect
                               (progn (check-file-descriptor next t (and private-parent final-parent))
                                      (sb-posix:close dir) (setf dir next next nil))
                            (when next (sb-posix:close next)))))
               (setf fd (checked-openat dir (car (last parts)) nil))
               (check-file-descriptor fd nil t)
               (with-open-stream (stream (sb-sys:make-fd-stream fd :input t :element-type '(unsigned-byte 8) :auto-close t))
                 (setf fd nil)
                 (let ((bytes (make-array +private-text-limit+ :element-type '(unsigned-byte 8) :fill-pointer 0)))
                   (loop for byte = (read-byte stream nil nil) while byte do
                     (when (= (length bytes) +private-text-limit+) (fail :oversized))
                     (vector-push byte bytes))
                   (sb-ext:octets-to-string bytes :external-format :utf-8))))
          (when fd (sb-posix:close fd)) (when dir (sb-posix:close dir))))
    (client-error (c) (error c))
    (error () (fail :unsafe-file))))

(define-condition invalid-ini (client-error)
  ((line :initarg :line :reader invalid-ini-line))
  (:report (lambda (c s) (format s "trixd: invalid INI at line ~D" (invalid-ini-line c)))))

(defun ini-value-p (key value)
  (and (plusp (length value))
       (cond ((equal key "PORT")
              (and (cl-ppcre:scan "\\A[0-9]{1,5}\\z" value)
                   (let ((port (parse-integer value))) (and (<= 1 port 65535) (/= port 7071)))))
             ((equal key "ROOTUS") (member value '("true" "false") :test #'equal))
             ((equal key "CONTROLLER") (controller-name-p value))
             ((member key '("CA_FILE" "CONTRACT") :test #'equal)
              (and (char= #\/ (char value 0)) (not (some (lambda (c) (find c "[]*?\\")) value))))
             ((equal key "PASSWORD") t)
             (t (<= (length value) 255)))))

(defun parse-native-ini (text)
  (let ((values (make-hash-table :test #'equal)) (section nil) (line-number 0)
        (keys '("CONTROLLER" "PORT" "CA_FILE" "CONTRACT" "USERNAME" "PASSWORD"
                "ROLE" "SOURCE" "ISSUER" "ROOTUS")))
    (labels ((invalid () (error 'invalid-ini :kind :invalid-ini :line line-number)))
      (with-input-from-string (in text)
        (loop for line = (read-line in nil nil) while line do
          (incf line-number)
          (when (and (plusp (length line)) (char= (char line (1- (length line))) #\Return))
            (setf line (subseq line 0 (1- (length line)))))
          (when (some (lambda (c) (or (< (char-code c) 32) (<= 127 (char-code c) 159))) line) (invalid))
          (let ((trimmed (string-trim " " line)))
            (cond ((or (zerop (length trimmed)) (find (char trimmed 0) "#;")))
                  ((string= trimmed "[API]") (when section (invalid)) (setf section t))
                  (t (let ((equals (position #\= line)))
                       (unless (and section equals) (invalid))
                       (let ((key (subseq line 0 equals)) (value (subseq line (1+ equals))))
                         (unless (and (member key keys :test #'equal) (not (nth-value 1 (gethash key values)))
                                     (ini-value-p key value)) (invalid))
                         (setf (gethash key values) value))))))))
      (unless (and section (every (lambda (key) (gethash key values))
                                  '("CONTROLLER" "CA_FILE" "CONTRACT" "USERNAME" "PASSWORD")))
        (invalid))
      values)))

(defun read-native-client (directory allow audit)
  "Create an independent native transport client and return it and the password."
  (unless (and (uiop:absolute-pathname-p directory) (uiop:directory-pathname-p directory))
    (fail :invalid-profile))
  (let* ((config (parse-native-ini (read-private-text (merge-pathnames "trixd.ini" directory) t)))
         (port (parse-integer (gethash "PORT" config "7070")))
         (rootus (gethash "ROOTUS" config "false"))
         (ca (gethash "CA_FILE" config)) (contract (gethash "CONTRACT" config)))
    (values (make-client :controller (gethash "CONTROLLER" config) :port port
                         :ca-file ca :contract contract :principal (gethash "USERNAME" config)
                         :role (gethash "ROLE" config "reader") :source (gethash "SOURCE" config "local")
                         :issuer (gethash "ISSUER" config "trixd") :kind "user"
                         :rootus (equal rootus "true") :audit audit
                         :allow (adjoin "auth-token" (copy-list allow) :test #'equal))
            (gethash "PASSWORD" config))))
