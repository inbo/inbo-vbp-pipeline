variable "TAG" {
  default = "dev"
}

variable "CACHE_TAG" {
  default = "dev"
}

variable "DOCKER_REPO" {
  default = "local"
}

target "pipelines" {
  context = "./pipelines"
  cache-from = ["${DOCKER_REPO}/inbo-vbp-pipelines:${CACHE_TAG}"]
  # Always re-run the OS package upgrade instead of reusing a cached layer with outdated packages
  no-cache-filter = ["os-base"]
  tags = ["${DOCKER_REPO}/inbo-vbp-pipelines:${TAG}"]
}

