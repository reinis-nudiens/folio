# Folio

Folio is a native spreadsheet editor for macOS 14 and later. It runs on Apple silicon and Intel Macs. Workbook editing and calculation run on the Mac.

![Folio’s Studio budget workbook with an active formula, recent downloads, and Google Sheets in the sidebar](docs/screenshots/workbook.png)

## Install

1. On a Mac with Xcode installed, run `./scripts/package.sh` from the repository root.
2. Unzip `dist/Folio-macOS.zip` and open **Folio.app**. The first launch includes three editable example workbooks.
3. Choose **File → Open File** to import an Excel, CSV, TSV, or Folio workbook. Folio works on a local copy. Use the **File** menu to export it.

**Recent downloads** in the sidebar shows spreadsheets added to Downloads in the last 48 hours. Click a file to open a local copy. Allow Downloads access if macOS asks.

To open spreadsheets in Folio from Finder, move the app to Applications and choose **File → Make Folio the Default Spreadsheet App**. This applies to `.xlsx`, `.csv`, `.tsv`, and `.folio`.

The workspace is saved automatically in `~/Library/Application Support/Folio/Library.json`. The build is ad hoc signed for local use.

## Connect Google Sheets

![Folio’s Google Sheets sidebar showing sample shared workbooks and local edits ready to sync](docs/screenshots/google-sheets.png)

The screenshots use sample workbooks and Google Sheets listings.

1. In a Google Cloud project, enable the Google Sheets API and Google Drive API. Configure the OAuth consent screen with the `spreadsheets` and `drive.metadata.readonly` scopes. Add your Google account to the test users if the OAuth app is in testing mode.
2. Create an OAuth client of type **Desktop app** and download its JSON.
3. In Folio’s sidebar, choose **Add OAuth client…**, select the downloaded JSON, and choose **Sign in with Google**.
4. Sign in in your browser and return to Folio. Browse **Recent**, **Shared with me**, **Starred**, or **All sheets** in the **Google Sheets** section. Search matches the start of the title. Use **Open Google link** to paste a spreadsheet link or ID.
5. Edit cells in Folio. Choose **Sync changes** to check Google for changes, send your edited values and formulas, and refresh the workbook. Choose **Refresh from Google** when you have no pending edits. Google write permissions are required to send changes.

If you’re already signed in, choose **Connect Google Drive** in the sidebar and approve access to file metadata. Folio uses it to list spreadsheets. The current unfiltered collection refreshes about every five minutes while Folio is active. The sidebar’s refresh button reloads the listing on demand. Folio stores the OAuth configuration and session in macOS Keychain.

Folio retains a local copy and pending edits while offline. Sync sends only changed cells. If the same cell changed in Folio and Google, the conflict reviewer lets you choose which value to keep. Folio checks Google again before applying your choices. Google can still accept an edit from another collaborator between Folio’s final check and its write.

[Google Desktop OAuth setup](https://developers.google.com/identity/protocols/oauth2/native-app) · [Google Drive permissions](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) · [Google Sheets API](https://developers.google.com/workspace/sheets/api/reference/rest)

## Edit workbooks

- Click a cell and type to replace its contents. Double-click or press Return to edit it in place.
- Use the formula bar to edit a value or formula. Type a cell address in the box to the left of the formula bar to jump to it.
- Use Shift-click, Shift-arrow, or drag to select a range. Command-C, Command-X, and Command-V work with tab-separated data.
- Use Command-F to find a cell address or value. Press Return repeatedly to move through matches.
- Local sheets support formulas, cell formatting, tabs, and bulk paste. The workbook actions menu can add rows or columns and export files.
- Formulas support arithmetic, comparisons, ranges, cross-sheet references, and common functions including SUM, AVERAGE, COUNT, IF, IFERROR, and ROUND.

Folio supports up to 10,000 rows and 256 columns per sheet. Excel interchange covers cell values, formulas, and basic formatting. Charts, pivots, macros, and advanced Excel layouts fall outside this release. Google Sheets connections sync cell values and formulas. Google calculates unsupported formulas when the workbook syncs.

## Developer Mode preview

These captures show real output from the local Developer Mode build of `folio-cli`, using sample workbooks.

![Folio CLI help and sheet names from a sample workbook](docs/screenshots/cli-commands.png)

![Folio CLI showing calculated values in selected ranges from a Folio workbook and a CSV](docs/screenshots/cli-workbooks.png)

## Build and test

```sh
swift test
./scripts/package.sh
```

The packaging script creates a universal `dist/Folio.app` and `dist/Folio-macOS.zip`.
