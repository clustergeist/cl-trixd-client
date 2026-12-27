;;; Use only via sbcl --script in a fresh process with core dumps disabled.
(require :asdf)
(assert (not (find-package :trixd)))
(with-open-file (limits "/proc/self/limits")
  (let ((line (loop for line = (read-line limits nil nil) while line
                    when (uiop:string-prefix-p "Max core file size" line) return line)))
    (assert (and line (eql 0 (parse-integer line :start (length "Max core file size") :junk-allowed t))))))
(asdf:load-asd (truename "cl-trixd-client.asd"))
(asdf:load-system "cl-trixd-client")
(assert (not (find-package :clustergeist-broker)))
(assert (not (fboundp 'trixd:broker-adapter)))
(let ((output (first (uiop:command-line-arguments))))
  (assert (and output (not (probe-file output))))
  (sb-ext:save-lisp-and-die output :toplevel
    (lambda () (assert (= 83 (length (trixd:operations))))
      (write-line "trixd: fresh native-only image passed") (sb-ext:exit))))
