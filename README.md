# medialog_fias

Flutter Desktop / Dart module for controlled FIAS/GAR updates in Medialog.

## Current development state

The repository initially contained the database schema export in `docs/addr.sql`.
The first implementation slice establishes the update pipeline and its safety
contracts. The concrete official FIAS catalog adapter, GAR XML parser, SQL Server
staging/backup/apply implementation and desktop screens are being added in
subsequent slices.

## Safety rules

- No changes are made when the source release is already applied.
- Downloaded data is prepared and validated before the database is touched.
- A complete backup is a hard prerequisite for applying an update.
- Applying data and post-apply checks are separate explicit phases.
- The update journal is independent of the address-data transaction.
- Internal Medialog IDs and application-owned columns must be preserved.
- SQL Server compatibility is kept at SQL Server 2012 / compatibility level 100.
- GitHub Actions are not used; builds and tests are run locally.

## Development

Requires Dart 3.10+ and Flutter 3.38+ because the selected SQL Server driver
uses Dart native assets.

```sh
flutter pub get
flutter test
flutter run -d windows
```

The current schema reference is [docs/addr.sql](docs/addr.sql).
