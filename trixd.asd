(asdf:defsystem "trixd"
  :description "TrinityX tools for Autolith."
  :version "0.2.0"
  :defsystem-depends-on ("autolith-asdf")
  :class "autolith-asdf:system"
  :depends-on ("autolith-manager" "argo" "cl-trixd-client")
  :capabilities ("tool")
  :activate "trixd-lode:activate"
  :components ((:module "lode" :serial t
                :components ((:file "tools") (:file "commands") (:file "selection")))))
