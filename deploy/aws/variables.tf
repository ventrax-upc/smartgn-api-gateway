variable "name" {
  type    = string
  default = "smartgn"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,19}$", var.name))
    error_message = "Use a lowercase resource prefix of up to 20 characters."
  }
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = set(string)
}

variable "private_subnet_ids" {
  type = set(string)
}

variable "web_certificate_arn" {
  description = "Regional ACM certificate covering both the API and SPA hostnames."
  type        = string
}

variable "provider_receipts_enabled" {
  description = "Enable authenticated Resend, Twilio and Infobip callbacks on the Gateway."
  type        = bool
  default     = false
}

variable "api_hostname" {
  type = string
}

variable "spa_hostname" {
  type = string
}

variable "mqtt_hostname" {
  description = "Public hostname present in the certificate served by EMQX."
  type        = string
}

variable "hosted_zone_id" {
  description = "Route 53 public zone containing all three hostnames."
  type        = string
}

variable "landing_origin" {
  description = "Exact HTTPS origin serving the static Landing Page, with no path or trailing slash."
  type        = string
  validation {
    condition     = can(regex("^https://[A-Za-z0-9.-]+$", var.landing_origin))
    error_message = "Supply a single HTTPS origin, with no path or port."
  }
}

variable "gateway_image" {
  description = "Private ECR Gateway image URI pinned to a SHA-256 digest."
  type        = string
}

variable "spa_image" {
  description = "Private ECR SPA image URI pinned to a SHA-256 digest."
  type        = string
}

variable "edge_tls_image" {
  description = "Private ECR image URI for Nginx stable alpine slim, pinned to a SHA-256 digest."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9/_-]+@sha256:[a-f0-9]{64}$", var.edge_tls_image))
    error_message = "Provide a private ECR image pinned by digest."
  }
}

variable "edge_tls_secret_arn" {
  description = "Same-account Secrets Manager JSON secret containing EDGE_TLS_CERT_PEM and EDGE_TLS_KEY_PEM."
  type        = string
}

variable "edge_tls_secret_kms_key_arn" {
  description = "Customer-managed key encrypting the edge TLS secret. Null uses the AWS-managed key."
  type        = string
  default     = null
}

variable "gateway_secret_arn" {
  description = "Same-account Secrets Manager JSON secret containing Gateway application secrets and provider receipt credentials when enabled."
  type        = string
}

variable "gateway_secret_kms_key_arn" {
  description = "Customer-managed key encrypting the Gateway secret. Null uses the AWS-managed key."
  type        = string
  default     = null
}

variable "gateway_dependencies" {
  description = "Private HTTPS origins and owning security groups for Gateway dependencies. Keys are Gateway URL environment variables."
  type = map(object({
    url               = string
    port              = number
    security_group_id = string
  }))
  validation {
    condition = toset(keys(var.gateway_dependencies)) == toset([
      "IAM_URL", "INSTALLATION_URL", "SUPPORT_URL", "PAYMENTS_URL", "MONITORING_URL",
      "ALERTING_URL", "SMARTGN_CONFIG_URL", "SMARTGN_ADMIN_URL"
    ])
    error_message = "Provide all eight Gateway dependency origins, using their environment variable names."
  }
  validation {
    condition     = alltrue([for dep in values(var.gateway_dependencies) : can(regex("^https://[A-Za-z0-9.-]+:${dep.port}$", dep.url))])
    error_message = "Each dependency must use a private HTTPS DNS origin with its declared port and no path."
  }
}

variable "gateway_admin_username" {
  type = string
}

variable "config_profile" {
  description = "Config Server profile used by the Gateway."
  type        = string
  default     = "production"
}

variable "mqtt_client_cidrs" {
  description = "CIDRs used by field devices. Full Internet access requires explicitly passing 0.0.0.0/0."
  type        = set(string)
  validation {
    condition     = length(var.mqtt_client_cidrs) > 0
    error_message = "Supply at least one IPv4 device CIDR."
  }
}

variable "broker_target_ip" {
  description = "Private IPv4 address of an EMQX TLS listener serving the MQTT hostname certificate."
  type        = string
}

variable "broker_security_group_id" {
  type = string
}

variable "alarm_topic_arn" {
  description = "Existing SNS topic with confirmed operators subscribed."
  type        = string
}
