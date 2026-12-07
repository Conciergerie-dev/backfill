# Native Phoenix authentication

Browser authentication uses email/password and opaque random tokens in the signed
Phoenix session. Only SHA-256 token digests are stored in `user_auth_tokens`.
Sessions expire after 30 days and are revoked on logout, password recovery, user
deactivation, and membership removal. Connected LiveViews retain the force-logout
hook. Current membership and role are loaded whenever a request authenticates.

Passwords use bcrypt. Browser password setup and recovery use an emailed, single-use
token valid for 30 minutes. Instance operators can also use local recovery below. Saving a password revokes all sessions and asks the user
to log in; the email link itself does not log anyone in. Responses do not reveal
whether an email is registered. Public registration remains disabled; invited
users can accept their invitations through verified password setup. Optional
native authenticator MFA stores encrypted secrets and rejects reused codes.

## Local first-owner setup

Migrations and seeds do not create an owner or default password. Seeds install
reference data only. Provisioning requires access to the instance shell; there is
no public first-visitor setup endpoint. The operation locks setup against other
user/company writers and refuses any instance that already contains a user **or**
company. It creates one confirmed native identity, one company, and one accepted
admin membership in a transaction. The initial owner is also a system admin.

Create a private password file using a password manager or a local editor (do not
put the password in shell history). Restrict its permissions, for example with
`chmod 600 /private/path/owner-password`. The password must be at least 12 characters
and at most 72 UTF-8 bytes. A single trailing newline is accepted. Set:

```sh
export BACKFILL_OPERATOR_EMAIL=owner@example.com
export BACKFILL_OPERATOR_COMPANY='My company'
export BACKFILL_OPERATOR_PASSWORD_FILE=/private/path/owner-password
mix backfill.owner bootstrap
```

For a running release, pass non-secret options explicitly:
`bin/backfill rpc 'Backfill.Release.owner_bootstrap(email: "owner@example.com", company_name: "My company", password_file: "/private/path/owner-password")'`.
RPC-client environment variables do not change the running server's environment.
The password file must be readable by the application UID inside the instance;
managed installations should use `./backfill owner bootstrap` from the
[operations procedure](../../ops/README.md#first-backfill-admin-and-recovery-without-email),
which selects the saved Compose project and streams a private operator-side file.
Remove the local file after success. The command never prints the password. Sign in and finish company setup.
Do not use bootstrap for an upgrade or an existing identity.

## Recovery without email

Use the existing identity's email and a new private password file as above, then
run `mix backfill.owner recover`, or on the running release,
`bin/backfill rpc 'Backfill.Release.owner_recover(email: "owner@example.com", password_file: "/private/path/owner-password")'`. Recovery preserves user,
company and membership UUIDs, roles and audit links. It revokes **all** session and
reset tokens and disconnects connected LiveViews. Unknown or deactivated users
are refused; invalid passwords leave the previous credentials and sessions intact.

Managed Compose installations use `./backfill owner recover --email EMAIL
--password-file PATH` from the original operations directory. The CLI selects the
active saved project after upgrades or rollbacks. It preserves TOTP unless
`--reset-totp` is explicitly supplied and does not inherit the server's old
`BACKFILL_OPERATOR_RESET_TOTP` value.

TOTP is preserved by default. If the authenticator is lost, explicitly set
`BACKFILL_OPERATOR_RESET_TOTP=true` for the Mix command, or pass `reset_totp?: true` to the release RPC for this operation. It clears the encrypted
secret and replay counter as well as the enabled flag. Enroll a new authenticator
after signing in. Remove the flag afterward. These are privileged local operations,
not application APIs; never wire them to a browser or REST route.

## Optional delivery

Configure Postmark or SMTP to send password resets and invitations. Set a
verified sender address for the installation. Operators can bootstrap an owner
and recover access through the local commands above even when mail delivery is
unavailable. [Optional services](../../ops/README.md#optional-services-and-external-databases)
