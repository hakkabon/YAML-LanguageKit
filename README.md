# YAML-LanguageKit

An embedded YAML **metadata profile** for Markdown front matter, built with Grammar, Lexer, LL-Parsing, IncrementalParsing and Language-Tooling. It is not a complete YAML processor.

## Supported profile

Top-level plain or quoted keys; empty, plain, quoted, numeric, boolean and null values; comments; flow sequences and mappings, including nested and multiline flow collections. Plain strings can contain URLs, apostrophes, Unicode and embedded hashes. Example:

```yaml
title: A small document
draft: false
tags: [grammar, editing]
options: {theme: dark, count: 3}
```

Indented block maps/sequences, block scalars, anchors, aliases, tags and directives are outside this profile. These receive information notices and no guessed repairs. This package does not decode metadata into application values, validate a schema, format YAML, or register a standalone `.yaml` editor.

## Ownership

`Resources/YAMLMetadata.grammar` is the executable grammar and lexical definition. Grammar reads and lowers it; Lexer performs restart-and-converge tokenization; LL-Parsing owns predictive parsing, reusable parser regions and delimiter recovery. This package admits the metadata profile and projects shared diagnostics, tokens, recovery edits and reuse evidence into Language-Tooling.

The Markdown host owns opening/closing `---` envelopes, source projection and preview omission. The provider receives only the header body. Repairs insert missing quote or flow-collection delimiters; they never delete user text. Unsupported syntax is excluded from predictive validation after its notice.

`YAMLMetadataProvider` exposes no file extensions. Compose it through `EmbeddedLanguageProvider`; Markdown-LanguageKit's default provider already does this. Sessions retain native lexer/parser state, although admission and output projection still scan the current metadata body. No document-wide sublinear performance claim is made.

## Validation

Run `swift test --jobs 2`. Tests cover profile examples, recovery boundaries, unsupported forms, native reuse evidence and a seeded incremental-versus-fresh analysis campaign. `Tests/Fixtures` provides small human-readable examples for host integration.
