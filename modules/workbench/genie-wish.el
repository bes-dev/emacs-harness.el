;;; genie-wish.el --- Load legacy configuration files -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: Apache-2.0
;;; Commentary:
;; Keep standalone initializers usable without loading the chat stack.
;;; Code:
(defvaralias 'genie-wish-directory 'workbench-extension-directory)
(require 'workbench-extension)
(defalias 'genie-wish-load #'workbench-extension-load)
(defalias 'genie-wish-load-file #'workbench-extension-load-file)
(defalias 'genie-wish-list #'workbench-extension-list)
(defalias 'genie-wish-on #'workbench-extension-on)
(defalias 'genie-wish-off #'workbench-extension-off)
(defalias 'genie-wish-keep #'workbench-extension-keep)
(defalias 'genie-wish-sync #'workbench-extension-sync)
(defalias 'genie-wish-disabled #'workbench-extension-disabled)
(defalias 'genie-wish-off-file #'workbench-extension-off-file)
(defalias 'genie-wish-forget-file #'workbench-extension-forget-file)
(provide 'genie-wish)
;;; genie-wish.el ends here
