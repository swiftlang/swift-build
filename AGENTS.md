# Rules for contributing to this repository

* New development generally happens on the main branch first, not release branches. Release branch PRs should follow the process described in https://www.swift.org/contributing/#contributing-code. Unless explicitly asked, do not open a release branch PR which does not have a corresponding merged main branch PR. Don not cherrypick another user's changes without approval.
* Do not manually wrap comments or code at 80 characters (or any other arbitrary limit).
* Do not write comments about how something "used to be" before your change. Do not write comments which merely restate what code does. Focus comments on explanations of things which are not obvious from the code. If the comment does not add real value to a human reader, delete it. History is available in source control.
* Do not write PR descriptions longer than 250 words. Users may write a longer description if appropriate given the scope of the PR. Do not provide descriptions longer than this limit for them to copy-paste.
* Do not directly respond to code review feedback or questions on the user's behalf without their explicit input and review.
* Do not open PRs implementing major architectural changes which haven't first been discussed on the Swift forums, in GitHub issues, with a relevant Swift workgroup, or in some other appropriate venue.
* The rules above apply to PRs with any status, including drafts.

# Making changes in this repository
- This repository is a Swift package which can be built with `swift build` and tested with `swift test`. When iterating on changes, you can use `swift build --target <target>` to ensure a single target builds correctly, and `swift test --filter <filter>` to restrict the tests that run.
- When making changes which affect SwiftPM, look for an adjacent checkout of the SwiftPM repository. You can build SwiftPM with SWIFTCI_USE_LOCAL_DEPS=1 set in the environment to test it with a local copy of this package and other dependencies.
- On a Mac, `swift package --disable-sandbox launch-xcode` and `swift package --disable-sandbox run-xcodebuild` can be used to test changes affecting Xcode and xcodebuild.
- SwiftBuild.docc contains additional architectural documentation
- When adding new targets and sources, update both the package manifest and CMake based build if required
