# Seeds are reference data only. Owner setup is a separate local operation:
# mix backfill.owner bootstrap (see docs/security/native-authentication.md).
# No credentials, companies, or financial documents are created implicitly.
Backfill.Policies.sync_templates!()
Backfill.Setup.seed_initial_steps()
