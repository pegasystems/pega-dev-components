# Pegasystems Development Components

This repository hosts the link to the latest version of development components used by the Pega Platform.

To view the list of components: [https://pegasystems.github.io/pega-dev-components](https://pegasystems.github.io/pega-dev-components/)

For API access, use : [https://pegasystems.github.io/pega-dev-components/index.json](https://pegasystems.github.io/pega-dev-components/index.json)

## index.json Schema

The [index.json](https://github.com/pegasystems/pega-dev-components/index.json) file contains information about available packages, their versions, and associated resources.

```json
{
  "packages": [
    // Array of package definitions
    {
      "name": "name", // Friendly name of the package to display to user
      "package": "package-name", // Name of the package - use dash for word separation - all lowercase (e.g., "blueprint-import")
      "versions": [
        // Array of available versions for this package
        {
          // Compatibility with Pega Platform version (e.g., "23.1.0" or "23.1")
          // For multi-version support, use a comma separated list like "8.8,23.1,...
          "platformVersion": "xx.x.x",
          "latestVersion": "x.x.x", // Latest version of this package (e.g., "1.0.1")
          "updateDate": "YYYY-MM-DD", // Date when package was last updated
          "binaries": [
            // Array of downloadable binary files - You should have at least one entry in the array
            {
              // Name of the binary ("MAIN" is required)
              // You can include other types of binaries with link if needed
              "name": "binary-name",
              "url": "binary-url" // URL to download the binary file
            }
          ],
          "documentation": [
            // Array of documentation resources
            {
              // Name of the documentation ("README" is required for documentation)
              // You can include other types of documentations and link if needed
              "name": "doc-name",
              "url": "doc-url" // URL to access the documentation - could be from this repo or from a different domain
            }
          ],
          "releaseNotes": [
            // Optional release notes resource for this component and Pega Platform version
            {
              "name": "RELEASE_NOTES",
              "url": "release-notes-url" // Absolute URL of the static JSON file, like the binaries' URLs
            }
          ]
        }
      ]
    }
  ]
}
```

Each package can have multiple versions supporting different Pega Platform releases, with their respective binaries, documentation, and optional release notes links. Each version entry represents one Pega Platform version. Release notes belong in the separate `releaseNotes` array on that entry; `documentation` remains for general documentation resources.

## Release notes

AI Authoring Rules release notes are served as static JSON files keyed by both the component version and Pega Platform version:

```text
GET /pega-dev-components/assets/components/ai-authoring-rules/1.8.0/release-notes-26.1.0.json
```

The response contains `package`, `version`, `platformVersion`, `releaseDate`, and a `changes` array with a `type` and `description` for each entry. `platformVersion` must exactly match the `platformVersion` in `index.json`.

For each supported Pega Platform version, save notes at:

```text
assets/components/ai-authoring-rules/<component-version>/release-notes-<platformVersion>.json
```

For example, `1.8.0` on Pega Platform `26.1.0` uses `assets/components/ai-authoring-rules/1.8.0/release-notes-26.1.0.json`. A platform with no applicable changes can use an empty `changes` array.

Start from [`templates/release-notes.template.json`](templates/release-notes.template.json): copy it to the path above, then replace the `<...>` placeholders and `YYYY-MM-DD`, and remove the example changes that do not apply. The homepage styles the change types `feature`, `improvement`, and `fix`; any other non-empty `type` is shown with the default style.

The current `index.json` structure is unchanged: each package lists the newest component version for each Pega Platform version. If a matching notes file exists, that version entry contains an optional `releaseNotes` array with a `RELEASE_NOTES` URL. Like the binaries, it is an absolute URL to a static file on GitHub Pages. Older notes files remain available by their URL but are not kept as history in `index.json`.

```json
{
  "releaseNotes": [
    {
      "name": "RELEASE_NOTES",
      "url": "https://pegasystems.github.io/pega-dev-components/assets/components/ai-authoring-rules/1.8.0/release-notes-26.1.0.json"
    }
  ]
}
```

The homepage reads links that start with `https://pegasystems.github.io/pega-dev-components/` from the same origin it was loaded from, so the button and modal also work from a local server before the files are published. The homepage shows a release notes button in each platform row where a notes resource is configured and reachable. It checks each distinct link once per page load using an HTTP `HEAD` request. Missing files show no button; availability-check failures are logged to the browser console and also leave the button absent.

The button opens a modal with the component name, component version, Pega Platform version, release date, and categorized changes. The modal rejects notes whose package, component version, or platform version do not match the selected catalog row, and loading errors appear inside the modal. Close it with the top-right close control, **Done**, or Escape.

Before running `scripts/genai_release.sh`, add the release notes files for the new component version. The release script (enabled for this package by `catalog.release_notes` in its manifest) links each supported Pega Platform version to its matching file. If a file is missing, it removes any stale `releaseNotes` link for that platform and warns; it never leaves a row pointing at notes for an older component version. The catalog verifier checks that each linked file exists and matches the package, component version, Pega Platform version, and schema.

### Test locally

From the repository root, start a local server:

```bash
python3 -m http.server 8000 --bind 127.0.0.1
```

Open [the local catalog](http://127.0.0.1:8000/) and select **Release notes** in a Pega Platform row to try the modal. You can also open [the local 26.1.0 release notes endpoint](http://127.0.0.1:8000/assets/components/ai-authoring-rules/1.8.0/release-notes-26.1.0.json) directly, or fetch it with:

```bash
curl --fail --silent --show-error \
  http://127.0.0.1:8000/assets/components/ai-authoring-rules/1.8.0/release-notes-26.1.0.json \
  | python3 -m json.tool
```

The local URL omits `/pega-dev-components` because the server serves the repository root directly. The `index.json` links stay absolute (`https://pegasystems.github.io/pega-dev-components/...`); the homepage and `scripts/verify_catalog.py` map them onto the local server. A platform without a release notes file returns HTTP 404 with the server's standard error page, not a JSON error. Stop the local server with Ctrl+C.

## Homepage display settings

The homepage uses [`catalog-display.json`](catalog-display.json) to control visibility without changing the public catalog API in `index.json`. Hidden entries remain available through `index.json` and are still included in catalog verification.

Use `hiddenPackages` for package IDs and `hiddenVersions` for catalog entries. A hidden-version rule can match a component version (the `latestVersion` value), a Pega platform version, or both. The optional `package` field scopes a rule to one package; without it, the rule applies to all packages. Keep visibility entries in `catalog-display.json` so they have a single source of truth.

If a package has no versions left after filtering, its card is not shown. Remove an ID or version entry from `catalog-display.json` to show it again.
