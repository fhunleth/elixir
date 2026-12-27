<!--
  SPDX-License-Identifier: Apache-2.0
  SPDX-FileCopyrightText: 2021 The Elixir Team
  SPDX-FileCopyrightText: 2012 Plataformatec
-->

# Unicode syntax

Elixir uses Erlang/OTP's Unicode data. You can check the Unicode version
with `:unicode_util.spec_version()`.

Strings are UTF-8 binaries and charlists are lists of Unicode code points.
Elixir does not normalize the contents of string literals, charlists, or
quoted atoms.

## Identifiers

Elixir uses Erlang's `:unicode.is_id_start/1` and `:unicode.is_id_continue/1`
to decide which code points can start or continue an unquoted identifier.
An identifier may also start with `_` and end with `?` or `!`. Unquoted atoms
and keyword keys may contain `@`.

Aliases remain ASCII-only and must start with an uppercase letter. Variables
and local calls cannot start with an uppercase or titlecase letter. An
unquoted atom such as `:Été` can start with one.

Elixir normalizes unquoted identifiers to NFC before creating atoms. For
example, `josé` and `jose` followed by a combining acute accent denote the
same identifier. Compatibility characters are not folded: `µs` (micro sign)
and `μs` (Greek mu) are distinct identifiers.

Identifiers may mix scripts. The tokenizer does not warn about visually
similar identifiers. Separate restrictions on explicit bidirectional
formatting controls in source literals and comments still apply.
