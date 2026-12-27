# This project already exists. Preserve the original Railway identities.
variable "existing" {
  type = object({
    project_id     = string
    environment_id = string
    services = map(object({
      service_id = string
      domain_id  = string
    }))
  })
  default = null
}

locals {
  adoption = var.existing == null ? {} : var.existing.services
}

import {
  for_each = var.existing == null ? {} : { project = var.existing }
  to       = railway_project.this
  id       = each.value.project_id
}
import {
  for_each = local.adoption
  to       = module.service[each.key].railway_service.this
  id       = each.value.service_id
}
import {
  for_each = local.adoption
  to       = module.service[each.key].railway_variable_collection.this
  id       = "${each.value.service_id}:production:PORT"
}
import {
  for_each = local.adoption
  to       = module.service[each.key].railway_custom_domain.this
  id       = "${each.value.service_id}:production:${local.public[each.key].hostname}"
}
