# tflint rules for ./tools/infra-check.ps1. The built-in terraform ruleset needs no plugin download.
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
