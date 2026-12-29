#!/usr/bin/env node
// Validates JSON files with zero dependencies: Node built-ins only, no npm install, no network.
//
// Comments and trailing commas (JSONC) are allowed only in files whose tools read them (allowsJsonc).
// Every other file must be plain JSON, because its reader may reject or ignore the whole file: for
// .claude/settings.json that would mean its deny rules.
//
// For JSONC, a small state machine walks each file once, tracking strings and backslash escapes so that
// `//`, `/*` and `,]` inside string values are left untouched. Outside strings it strips `//`
// line comments and `/* */` block comments, and drops a comma when the next significant
// character (after any whitespace or comments) is `}` or `]`. The result goes to JSON.parse().
//
// Usage: node scripts/validate-jsonc.js <file> [<file> ...]
// Exits 0 when every file parses; otherwise prints "<file>: <error>" for each failure and exits 1.
'use strict';

const fs = require('fs');

// Decides by the path as given: *.jsonc, [.]devcontainer.json, tsconfig*.json, jsconfig*.json, .vscode/**.
function allowsJsonc(file) {
  const segments = file.split(/[\\/]/);
  const name = segments.pop();
  return (
    name.endsWith('.jsonc') ||
    /^\.?devcontainer\.json$/.test(name) ||
    /^[tj]sconfig.*\.json$/.test(name) ||
    segments.includes('.vscode')
  );
}

function stripJsonc(text) {
  const out = [];
  let pendingComma = -1; // index in `out` of a comma that may turn out to be trailing
  let afterValue = false; // previous significant character ended a value (so `,` may trail it)
  let i = 0;
  const n = text.length;

  while (i < n) {
    const ch = text[i];
    const next = text[i + 1];

    if (ch === '"') {
      // Copy the whole string literal, honouring backslash escapes.
      let j = i + 1;
      while (j < n && text[j] !== '"') {
        j += text[j] === '\\' ? 2 : 1;
      }
      out.push(text.slice(i, Math.min(j + 1, n))); // unterminated: JSON.parse reports it
      pendingComma = -1;
      afterValue = true;
      i = j + 1;
    } else if (ch === '/' && next === '/') {
      while (i < n && text[i] !== '\n') i += 1;
    } else if (ch === '/' && next === '*') {
      const end = text.indexOf('*/', i + 2);
      if (end === -1) throw new SyntaxError('Unterminated /* block comment');
      out.push(' ');
      i = end + 2;
    } else if (ch === ',') {
      out.push(ch);
      // Only a comma that follows a value can be trailing; `[,]` and `{,}` stay invalid.
      pendingComma = afterValue ? out.length - 1 : -1;
      afterValue = false;
      i += 1;
    } else if (ch === '}' || ch === ']') {
      if (pendingComma !== -1) out[pendingComma] = ' ';
      out.push(ch);
      pendingComma = -1;
      afterValue = true;
      i += 1;
    } else {
      out.push(ch);
      if (!/\s/.test(ch)) {
        pendingComma = -1;
        afterValue = ch !== '[' && ch !== '{' && ch !== ':';
      }
      i += 1;
    }
  }
  return out.join('');
}

function isJsonc(text) {
  try {
    JSON.parse(stripJsonc(text));
    return true;
  } catch {
    return false;
  }
}

// Throws when the text is not valid for this file.
function validate(file, text) {
  if (allowsJsonc(file)) {
    JSON.parse(stripJsonc(text));
    return;
  }
  try {
    JSON.parse(text);
  } catch (err) {
    if (!isJsonc(text)) throw err;
    throw new SyntaxError(`${err.message} (valid only with comments or trailing commas, but this file must be plain JSON)`);
  }
}

function main(files) {
  if (files.length === 0) {
    console.error('Usage: validate-jsonc.js <file> [<file> ...]');
    return 2;
  }
  let failed = 0;
  for (const file of files) {
    try {
      validate(file, fs.readFileSync(file, 'utf8'));
    } catch (err) {
      console.error(`${file}: ${err.message}`);
      failed += 1;
    }
  }
  return failed === 0 ? 0 : 1;
}

process.exitCode = main(process.argv.slice(2));
