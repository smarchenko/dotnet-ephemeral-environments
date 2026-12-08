# API contract safety

The question of every pull request: **what does a client that is running now do with the new API?** The Web and the
browser widget are deployed apart from the API (and a page may be cached), so for a while an old client calls a new API.
It is the API's version of the question [migrations.md](migrations.md) asks about the schema. In stage 4a
`GET /products` changed from an array to an object and no check noticed; this one reports it.

## How it works

1. **The contract is a file.** Every build of the API writes `docs/api/openapi.json`
   ([details](development.md#api-contract-snapshot)). A change of the API is visible in the diff of the pull request.
2. **The file is fresh.** Job `build-test` builds again and fails when the committed file differs.
3. **The file is compared.** Job `api-contract` runs [oasdiff](https://github.com/oasdiff/oasdiff) (Docker image pinned
   by digest) on the file at the merge base and the file of the pull request. Breaking changes fail the job; oasdiff's
   warnings are shown and do not fail it.

The same locally (Docker needed; build the API first, uncommitted changes count):

```powershell
./tools/api-contract-check.ps1 -BaseRef master
```

## When it fails

```
Breaking changes of the API compared with master:
    GET /products/{id} removed the required property `name` from the response with the `200` status
```

First try to make the change compatible:

- **Add, do not change.** A new field or endpoint breaks nobody.
- **Make new inputs optional**, with a default that keeps the old behaviour.
- **Renaming = adding the new name next to the old one.** Clients move; the old name is removed in a later release, when
  no client uses it. The same expand/contract shape as for [database columns](migrations.md#releases-in-order).

## Allowing a break on purpose

Add each reported line to `docs/api/breaking-allowed.txt`, with the reason right above it:

```
# reason: only the Web used it, and it stopped in the previous release
GET /products/{id} removed the required property `name` from the response with the `200` status
```

- The line is the whole change as printed. It allows that change and nothing else.
- Without a `# reason:` line, or with a line the check does not understand, the check fails.
- It counts **only in the pull request that adds it**. After the merge it does nothing, so there is nothing to clean up.
  To allow the same change again, add one more entry with its own reason.
- An entry that matches no change is a warning (a break you fixed after all, or a typo).

## What the check does not see

A green check is not proof that no client breaks. It reads the document, so it knows only what the document says.

- **A renamed or removed field of a request passes** (a warning only) when the document does not mark it required. So
  **an input the API demands gets `[Required]`**, not only a validation attribute (`CreateProductRequest`). Renaming an
  optional field stays green, and the server silently ignores what an old client still sends.
- **Responses the document does not describe**: `POST /products` is documented as `200` (it answers `201`), and the `400`
  and `404` answers are not listed.
- **Behaviour**: ordering, defaults, validation rules that are not in the schema, headers, a value that starts to be
  `null` where the schema does not say.
- **Who calls**: it checks the contract, not what the Web or the widget really read.
- `/chaos` is not part of the contract (an experiment switch).
- A break that oasdiff reports without a method and path (document-wide, for example security schemes) cannot be allowed
  through the file.
