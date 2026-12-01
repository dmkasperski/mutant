# Examples

Run mutation testing on the lines your branch changes:

```bash
dart pub global activate mutant
cd my_flutter_package
mutant run --diff $(git merge-base HEAD origin/main)
```

The whole package, failing below a score:

```bash
mutant run --all --threshold 80
```

After adding tests for surviving mutants, re-check just those:

```bash
mutant run --all --only 3b9c80943a --only 9676a0b1c8
```

- A runnable fixture app with deliberate test gaps: [`e2e/sample_app`](../e2e/sample_app).
- GitHub Actions: [`doc/workflows/mutation.yml`](../doc/workflows/mutation.yml).
- Claude writing the missing tests in CI: [`doc/workflows/mutation-fix-with-claude.yml`](../doc/workflows/mutation-fix-with-claude.yml).
