(code-review SKILL.md, simple-skills 4.0.0, lines 30-34)
5. **Security pass** (always, short): injection (SQL/shell/template — string-built queries are a
   finding), authn/authz per resource, secrets in code or logs, path traversal, SSRF, unsafe
   deserialization. One finding per issue with the exploit in one line.
