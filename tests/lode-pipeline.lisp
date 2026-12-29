;;;; Load in a fresh Autolith worker with the sibling broker ASDF systems registered.
(defpackage #:trixd-lode-tests (:use #:cl))
(in-package #:trixd-lode-tests)

(defvar *registry* (make-instance 'autolith::tool-registry))

(let* ((tests (uiop:pathname-directory-pathname *load-truename*))
       (root (uiop:pathname-parent-directory-pathname tests)))
  (let ((autolith::*user-init-loading-p* t))
    (autolith:declare-lode :system "trixd" :source (list :file (namestring root))))
  (asdf:load-asd (merge-pathnames "cl-trixd-client.asd" root))
  (asdf:load-asd (merge-pathnames "trixd.asd" root))
  (asdf:load-system "trixd")
  (asdf:load-system "cl-trixd-client/broker"))

(defclass pipeline-provider (autolith::model-provider)
  ((configuration :initarg :configuration :reader pipeline-configuration)
   (results :initarg :results :accessor pipeline-results)
   (requests :initform nil :accessor pipeline-requests)))

(defmethod autolith::provider-configuration ((provider pipeline-provider))
  (pipeline-configuration provider))

(defmethod autolith::provider-request-object
    ((provider pipeline-provider) conversation namespaces &key goal-context compaction-p)
  (declare (ignore provider goal-context))
  (values (argo:json-object
           "messages" (coerce (autolith::conversation-input-items-for-request
                                conversation :include-ephemeral-p (not compaction-p)) 'vector)
           "tools" namespaces)
          nil))

(defmethod autolith::provider-stream-turn
    ((provider pipeline-provider) (conversation autolith::conversation)
     &key tool-namespaces event-callback goal-context compaction-p)
  (declare (ignore tool-namespaces event-callback goal-context compaction-p))
  (push (copy-list (autolith::conversation-input-items-for-request conversation))
        (pipeline-requests provider))
  (or (pop (pipeline-results provider)) (error "Pipeline provider exhausted.")))

(defun pipeline-result (id items)
  (make-instance 'autolith::provider-result
                 :response-id id :output-items items
                 :tool-calls (remove-if-not #'autolith::function-call-item-p items)
                 :usage (argo:json-object "input_tokens" 1 "output_tokens" 1)
                 :metadata (make-instance 'autolith::provider-response-metadata)
                 :turn-completion :unspecified))

(defun pipeline-call (family arguments)
  (argo:json-object "type" "function_call" "call_id" "fixture-call"
                    "namespace" "trixd" "name" family
                    "arguments" (argo:json-encode arguments)))

(defun pipeline-answer ()
  (argo:json-object "type" "message" "role" "assistant"
                    "content" (vector (argo:json-object "type" "output_text" "text" "done"))))

(defun pipeline-run (configuration conversation family arguments)
  (let* ((provider (make-instance 'pipeline-provider :configuration configuration
                    :results (list (pipeline-result "one" (list (pipeline-call family arguments)))
                                   (pipeline-result "two" (list (pipeline-answer))))))
         (agent (autolith::agent-create :configuration configuration :provider provider
                                        :conversation conversation :tool-registry *registry*
                                        :worker :unused)))
    (autolith::agent-run-user-turn agent "Execute the fixture request.")
    (values provider (autolith::conversation-input-items conversation))))

(defun pipeline-outputs (items)
  (loop for item in items
        when (equal "function_call_output" (gethash "type" item))
          collect (gethash "output" item)))

(defun run-pipeline-smoke ()
  "Exercise a scripted provider through the agent, Lode registry and broker adapter."
  (let* ((dir (merge-pathnames (format nil "trixd-pipeline-~D-~D/" (sb-posix:getpid) (random 1000000000))
                               (format nil "/run/user/~D/" (sb-posix:geteuid))))
         (trixd-lode:*settings-path* (merge-pathnames "trixd.sexp" dir))
         (trixd-lode:*legacy-mode* nil)
         (calls 0)
         (trixd-lode:*audit* (lambda (event) (declare (ignore event))))
         (trixd-lode:*broker*
           (trixd:broker-adapter
            :send (lambda (socket profile method target &key headers body verify-peer)
                    (declare (ignore socket headers body verify-peer))
                    (assert (equal (list profile method target)
                                   '("lab" "GET" "/api/v1/system/health")))
                    (incf calls)
                    (values 200 nil (sb-ext:string-to-octets "{\"status\":\"ok\"}") nil)))))
    (sb-posix:mkdir (namestring dir) #o700)
    (unwind-protect
         (progn
           (with-open-file (out trixd-lode:*settings-path* :direction :output :if-exists :error)
             (write-string "(:auth (:mode :broker :default-profile \"lab\"))" out))
           (sb-posix:chmod trixd-lode:*settings-path* #o600)
           (let* ((run (autolith::lode-activate "trixd" :registry *registry*))
                  (configuration (autolith::configuration-create :data-root dir :cache-root dir
                                                                   :durable-p nil :defer-provider-validation-p t))
                  (conversation (autolith::conversation-create configuration :identifier "pipelinefixture")))
             (unwind-protect
                  (let ((ticket (trixd-lode::selection-ticket conversation configuration)))
                    (multiple-value-bind (provider items)
                        (pipeline-run configuration conversation "system"
                                      (argo:json-object "profile" "lab" "ticket" ticket "operation" "health"))
                      (assert (= calls 1))
                      (assert (= (length (pipeline-requests provider)) 2))
                      (assert (= (length (pipeline-outputs items)) 1))
                      (assert (search "ok" (first (pipeline-outputs items))))))
               (autolith::lode-deactivate run :registry *registry*))))
      (uiop:delete-directory-tree dir :validate t :if-does-not-exist :ignore))))

(defun run-pipeline-write (lose-reply-p)
  "Run a secret-reference write through the agent with a controlled wire callback."
  (let* ((dir (merge-pathnames (format nil "trixd-pipeline-write-~D-~D/" (sb-posix:getpid) (random 1000000000))
                               (format nil "/run/user/~D/" (sb-posix:geteuid))))
         (trixd-lode:*settings-path* (merge-pathnames "trixd.sexp" dir))
         (trixd-lode:*legacy-mode* nil)
         (mutations 0)
         (trixd-lode:*audit* (lambda (event) (declare (ignore event))))
         (trixd-lode:*broker*
           (trixd:broker-adapter
            :send (lambda (socket profile method target &key headers body verify-peer body-secrets)
                    (declare (ignore socket headers verify-peer))
                    (assert (equal (list profile method target)
                                   '("lab" "PUT" "/api/v1/identity/users/fixture")))
                    (assert (equal body-secrets '(("/password" . "fixture-secret"))))
                    (let ((payload (argo:json-decode (sb-ext:octets-to-string body :external-format :utf-8))))
                      (assert (equal "reader" (gethash "role" payload)))
                      (multiple-value-bind (value present-p) (gethash "password" payload)
                        (assert present-p)
                        (assert (null value))))
                    ;; Model an upstream mutation before either success or a lost reply.
                    (incf mutations)
                    (if lose-reply-p
                        (error 'clustergeist-broker:broker-error :code "truncated-frame")
                        (values 200 nil (sb-ext:string-to-octets "{\"status\":\"ok\"}") nil))))))
    (sb-posix:mkdir (namestring dir) #o700)
    (unwind-protect
         (progn
           (with-open-file (out trixd-lode:*settings-path* :direction :output :if-exists :error)
             (write-string "(:auth (:mode :broker :default-profile \"lab\") :mode :write :profiles ((:lab :allow (\"put-user\"))))" out))
           (sb-posix:chmod trixd-lode:*settings-path* #o600)
           (let* ((run (autolith::lode-activate "trixd" :registry *registry*))
                  (configuration (autolith::configuration-create :data-root dir :cache-root dir
                                                                   :durable-p nil :defer-provider-validation-p t))
                  (conversation (autolith::conversation-create configuration :identifier "pipelinewrite")))
             (unwind-protect
                  (let ((ticket (trixd-lode::selection-ticket conversation configuration)))
                    (multiple-value-bind (provider items)
                        (pipeline-run configuration conversation "identity"
                                      (argo:json-object "profile" "lab" "ticket" ticket "operation" "put-user"
                                                        "args" "{\"name\":\"fixture\",\"body\":{\"role\":\"reader\",\"password\":null}}"
                                                        "body_secrets" "{\"/password\":\"fixture-secret\"}"))
                      (assert (= mutations 1))
                      (assert (= (length (pipeline-requests provider)) 2))
                      (assert (= (length (pipeline-outputs items)) 1))
                      (assert (search (if lose-reply-p "broker-ambiguous-write" "ok")
                                      (first (pipeline-outputs items))))))
               (autolith::lode-deactivate run :registry *registry*))))
      (uiop:delete-directory-tree dir :validate t :if-does-not-exist :ignore))))

(defun run-pipeline-tests ()
  "Run agent-to-adapter tests with a mocked broker wire transport."
  (run-pipeline-smoke)
  (run-pipeline-write nil)
  (run-pipeline-write t)
  (format t "~&trixd: agent pipeline health, write and lost reply passed (mock broker wire).~%")
  t)
