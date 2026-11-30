variable "domain" {
  type        = string
  description = "Platform domain: apps on <app>.<domain>, API on api.<domain>, Studio on <domain>"
}

variable "zone_name" {
  type        = string
  default     = null
  description = "Existing Route 53 hosted zone holding <domain>: the domain itself, or a parent (e.g. example.com for apps.example.com). Ignored when create_zone is set"
}

variable "create_zone" {
  type        = bool
  default     = false
  description = "Create the hosted zone for <domain> (the parent's DNS lives elsewhere): delegate it with the name_servers output"
}

variable "region" {
  type    = string
  default = "eu-west-3"
}

variable "name" {
  type        = string
  default     = "platform"
  description = "Prefix of the AWS resource names"
}

variable "instance_type" {
  type        = string
  default     = "t3.xlarge" # 16 GB: the Studio image build needs about 8 GB (INSTALL.md §2)
  description = "EC2 instance type"
}

variable "volume_gb" {
  type        = number
  default     = 100
  description = "Root volume size (images, databases, Storage files, local backups)"
}

variable "office_hours" {
  type = object({
    timezone   = optional(string, "Europe/Paris") # IANA name: "America/New_York", "Asia/Tokyo"...
    start      = optional(string, "08:00")        # local time the VM starts
    stop       = optional(string, "19:00")        # local time it stops
    start_days = optional(string, "MON-FRI")      # cron day-of-week: "MON-FRI", "MON-SAT", "MON,WED,FRI", "*" (every day)
    stop_days  = optional(string, "*")            # every day: a manual start on a day off is stopped too
    # local hour of the daily backup (platform settings backup_hour and backup_timezone), inside the hours with a
    # margin before the stop for the run to finish
    backup_hour = optional(number, 18)
  })
  default     = null
  description = "Start and stop the VM on a schedule to save cost; apps, API, Studio and CI deployments are down in between (README). Null: always on"
  validation {
    condition     = var.office_hours == null ? true : alltrue([for t in [var.office_hours.start, var.office_hours.stop] : can(regex("^([01]?[0-9]|2[0-3]):[0-5][0-9]$", t))])
    error_message = "office_hours.start and office_hours.stop are times of day, HH:MM (e.g. \"08:30\")."
  }
  validation {
    condition     = var.office_hours == null ? true : contains(range(24), var.office_hours.backup_hour)
    error_message = "office_hours.backup_hour is a whole hour, 0 to 23."
  }
}

variable "admin_cidrs" {
  type        = list(string)
  default     = []
  description = "CIDRs allowed on port 22. Empty: no SSH at all, administration through SSM Session Manager"
}

variable "backup_bucket" {
  type        = string
  default     = ""
  description = "S3 bucket name for the backups (bucket names are global). Empty: <name>-backups-<account id>"
}

variable "dmarc_email" {
  type        = string
  default     = ""
  description = "Mailbox for the DMARC aggregate reports (rua). Empty: the DMARC record is published without reports"
}

# Install values (optional): with them, the env file is complete and remote-install.sh needs no option.
variable "acme_email" {
  type        = string
  default     = ""
  description = "Let's Encrypt account email (ACME_EMAIL)"
}

variable "admin_email" {
  type        = string
  default     = ""
  description = "First platform admin (ADMIN_EMAIL)"
}

variable "github_org" {
  type        = string
  default     = ""
  description = "GitHub organization holding the company's platform repository: sets CI_ALLOWED_WORKFLOWS and the repository cloned by remote-install.sh"
}

variable "platform_repo" {
  type        = string
  default     = "platform"
  description = "Name of the company's platform repository in github_org (INSTALL.md §7)"
}

variable "platform_ref" {
  type        = string
  default     = "main"
  description = "Branch or tag of the platform repository that remote-install.sh installs on the VM. CI_ALLOWED_WORKFLOWS stays pinned to main"
}

variable "platform_repo_url" {
  type        = string
  default     = ""
  description = "Clone URL remote-install.sh uses on the VM. Empty: https://github.com/<github_org>/<platform_repo>.git; git@github.com:<org>/<repo>.git with a deploy key on the VM (README)"
}
