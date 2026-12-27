variable "environment" {
  type        = string
  description = "Environment name, for example dev."
}

variable "account_id" {
  type = string
}

variable "region" {
  type = string
}

variable "autonomy_mode" {
  type        = string
  default     = "observe"
  description = "Starts at the safest level. Raising it is a reviewed code change."

  validation {
    condition     = contains(["observe", "approve", "auto"], var.autonomy_mode)
    error_message = "autonomy_mode must be observe, approve or auto."
  }
}
