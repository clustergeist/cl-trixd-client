;;;; Load in a fresh Autolith 0.80.0 SBCL worker, without loading the client first.
(defpackage #:trixd-lode-tests (:use #:cl))
(in-package #:trixd-lode-tests)

(defvar *registry* (make-instance 'autolith::tool-registry))

(defun tool (family)
  (find (concatenate 'string "trixd." family)
        (autolith::tool-registry-tools *registry*)
        :test #'equal :key #'autolith::tool-canonical-name))

(defun call-tool (family &rest inputs)
  (autolith::tool-result-content
   (autolith::tool-execute (tool family) (make-instance 'autolith::tool-context)
                           (apply #'argo:json-object inputs))))

(let* ((tests (uiop:pathname-directory-pathname *load-truename*))
       (root (uiop:pathname-parent-directory-pathname tests))
       (autolith::*lode-declarations* nil))
  (assert (not (find-package :trixd-client)))
  (let ((autolith::*user-init-loading-p* t))
    (autolith:declare-lode :system "trixd" :source (list :file (namestring root))))
  (asdf:load-asd (merge-pathnames "cl-trixd-client.asd" root))
  (asdf:load-asd (merge-pathnames "trixd.asd" root))
  (asdf:load-system "trixd")
  (setf (symbol-value (find-symbol "*LEGACY-MODE*" :trixd-lode)) t)
  (dotimes (cycle 2)
    (let ((run (autolith::lode-activate "trixd" :registry *registry*)))
      (unwind-protect
           (progn
             (assert (eq :active (autolith-manager:run-status run)))
             (assert (= 10 (length (autolith::tool-registry-tools *registry*))))
             (dolist (family '("auth" "system" "identity" "directory" "genders" "luna"
                               "prometheus" "services" "slurm" "ha-gate"))
               (let ((names (argo:json-decode (call-tool family "help" t))))
                 (assert (plusp (length names)))
                 (map nil (lambda (name)
                            (let ((reply (call-tool family "operation" name "help" t)))
                              (assert (equal family (gethash "family" (argo:json-decode reply))))))
                      names)))
             (when (zerop cycle)
               (load (merge-pathnames "lode-checks.lisp" tests))))
        (assert (null (autolith::lode-deactivate run :registry *registry*)))))
    (assert (null (autolith::tool-registry-tools *registry*)))))

(load (merge-pathnames "lode-settings.lisp" (uiop:pathname-directory-pathname *load-truename*)))
(load (merge-pathnames "selection.lisp" (uiop:pathname-directory-pathname *load-truename*)))

(format t "~&trixd: local discovery, fixture checks and two activation cycles passed.~%")
