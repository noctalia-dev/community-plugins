# AGENTS.md

## Start here

- Read [compositor setup](docs/setup.md), [backend architecture](docs/display-backends.md), and the relevant [verification checklist](docs/verification.md) before changing a backend.
- Follow a change through the normal entry points. `display_manager.py` is the stable CLI, `backend/display_manager.py` owns preview transactions, and `ui/service.luau` connects them to Noctalia. Keep compositor-specific behavior in its adapter.
- Keep supported capabilities, the read-only defaults, and per-compositor profile namespaces aligned across the adapter, panel, translations, and setup docs.

## Change and verify

1. Inspect native IPC behavior for the targeted compositor version. Review backend selection and rollback as well as the forward path.
2. Preserve the preview contract. Verify writes by IPC readback, bind rollback to the original session, keep unrelated edits intact, and protect the last active output. Keep persistent writes scoped to verified, managed configuration.
3. Run `python3 -m unittest discover -s tests -v`, `noctalia plugins lint .`, and `git diff --check`. Put the Luau CLI on PATH for the confirmation and service tests. Add focused regression coverage when existing tests miss a changed contract.
4. Follow the [local compositor testing guide](docs/local-compositor-testing.md) for live checks. Run one compositor at a time in a disposable VM. Use its active text console for DRM tests. Keep the compositor off the main desktop's user D-Bus and systemd manager.
5. Record the compositor version, output type, native readback, and coverage gaps in [verification](docs/verification.md). Report fixture tests, nested checks, and physical-display results separately. A rejected or skipped preview leaves rollback unverified.
