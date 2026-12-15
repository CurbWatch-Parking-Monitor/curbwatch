# CurbWatch project instructions

## Feature availability

- Implement requested features as active parts of the product. They must work after normal setup and migrations without an extra activation step.
- Do not add any switch to enable, disable, hide, or remove a feature without both a compelling technical reason and the project owner’s explicit prior permission for that specific switch. This applies even when it defaults to on. Explain the reason, why ordinary setup cannot meet the need, the default, and the production impact, then wait for approval. A request to build or deploy a feature does not grant permission to add a switch.
- Apply this rule to CurbWatch code and deployments, including Apollo configuration, environment variables, Compose profiles, build conditions, rollout controls, allowlists, admin switches, and client-side toggles. Do not use an existing control, deployment override, or missing worker to disable or hide a requested feature without explicit approval.
- Check the effective deployment settings as well as application defaults. Report any conflict. Do not encode an unapproved disabled state in tests or runbooks.
- Use complete provider credentials directly to determine whether delivery is available. Never require a second activation step after credentials are configured.
- Keep authentication, authorization, and user consent requirements intact.
