---
stage: gate
triggers:
  - provider: github
    event: check_suite_completed
    filter:
      repos: [acme/api-service]
      labels: [factory-gated]
      skip_bots: self
---
CI finished on a draft pull request labeled `factory-gated`. Enter the
`gate` stage with the pull request's number.
