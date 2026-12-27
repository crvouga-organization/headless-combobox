# Only the existing site and its release operations belong to this root.
variable "credential" {
  type = object({
    token          = string
    token_id       = string
    project_id     = string
    environment_id = string
    services = map(object({
      service_id = string
      domain_id  = string
    }))
  })
  sensitive = true
  nullable  = false
  validation {
    condition = length(trimspace(var.credential.token)) > 0 && alltrue([
      for id in concat([var.credential.token_id, var.credential.project_id, var.credential.environment_id],
      flatten([for s in values(var.credential.services) : [s.service_id, s.domain_id]])) : can(regex("^[0-9a-f-]{36}$", id))
    ]) && toset(keys(var.credential.services)) == toset(["headless-combobox-docs", "headless-combobox-svelte-example"])
    error_message = "Provide the verified project credential and all binding IDs."
  }
}

variable "image_tag" {
  type = string
  validation {
    condition     = can(regex("^[a-f0-9]{40}$", var.image_tag))
    error_message = "Release only a full Git revision."
  }
}
variable "image_owner" {
  type = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_-]*$", var.image_owner))
    error_message = "Use the existing Docker Hub namespace."
  }
}

locals {
  manifest = jsondecode(file("${path.module}/../../hosting.json"))
  services = local.manifest.services
  ids      = nonsensitive({ for key, value in var.credential : key => value if key != "token" })
  images   = { for name in keys(local.services) : name => "docker.io/${var.image_owner}/headless-combobox-${name}:${var.image_tag}" }
}

# Compare the credential to the independently recorded project, service and
# Railway domain. A project token can read only its own environment.
data "graphql_query" "binding" {
  for_each = local.services
  query_variables = {
    sid = local.ids.services[each.key].service_id
    eid = local.ids.environment_id
  }
  query = <<-GRAPHQL
    query Scope($sid: String!, $eid: String!) {
      projectToken { id projectId environmentId }
      serviceInstance(serviceId: $sid, environmentId: $eid) {
        serviceId environmentId serviceName
        domains {
          customDomains {
            id domain projectId environmentId serviceId targetPort
            status { verified verificationDnsHost verificationToken dnsRecords { recordType requiredValue purpose } }
          }
        }
      }
    }
  GRAPHQL
}

locals {
  bindings  = { for name, result in data.graphql_query.binding : name => jsondecode(result.query_response).data }
  instances = { for name, b in local.bindings : name => b.serviceInstance }
  domains   = { for name, s in local.instances : name => one(s.domains.customDomains) }
}

module "service" {
  for_each       = local.services
  source         = "./rollout"
  service_id     = local.ids.services[each.key].service_id
  environment_id = local.ids.environment_id
  image          = local.images[each.key]
  region         = "us-west2"
  service = merge(each.value, {
    railway = merge(try(each.value.railway, {}), { health_check = try(each.value.health_check, true) })
  })
}

removed {
  from = railway_project.this
  lifecycle { destroy = false }
}

output "project_id" {
  value = local.ids.project_id
  precondition {
    condition = (
      toset(keys(local.services)) == toset(keys(local.ids.services)) &&
      alltrue([for name, service in local.services : (
        can(service.build) && !can(service.image) &&
        !can(service.aliases) && !can(service.secrets) &&
        service.env.PORT == tostring(service.port) && length(service.env) == 1 &&
        local.bindings[name].projectToken.id == local.ids.token_id &&
        local.bindings[name].projectToken.projectId == local.ids.project_id &&
        local.bindings[name].projectToken.environmentId == local.ids.environment_id &&
        local.instances[name].serviceId == local.ids.services[name].service_id &&
        local.instances[name].environmentId == local.ids.environment_id &&
        local.instances[name].serviceName == name &&
        local.domains[name].id == local.ids.services[name].domain_id &&
        local.domains[name].domain == service.hostname &&
        local.domains[name].serviceId == local.ids.services[name].service_id &&
        local.domains[name].projectId == local.ids.project_id &&
        local.domains[name].environmentId == local.ids.environment_id &&
        local.domains[name].targetPort == service.port && local.domains[name].status.verified
      )])
    )
    error_message = "Both services must match the approved project token, environment and domains."
  }
}

output "services" {
  value = { for name, service in local.services : name => {
    hostname    = service.hostname
    health_path = try(service.health_path, "/")
    image       = local.images[name]
  } }
}
