# Vendored frontend dependencies

Annuity Studio embeds decimal.js and its MIT notice directly in [the calculator](../../annuity-studio.html). It needs no external script at runtime.

| Archive member | Version | Exact source URL | SHA-256 of raw member |
| --- | --- | --- | --- |
| `package/decimal.js` | 10.6.0 | https://registry.npmjs.org/decimal.js/-/decimal.js-10.6.0.tgz | `6e99821f8204c5f611b56077e3fce056a1562d22bc341a1f4af01afe7e527d83` |
| `package/LICENCE.md` | 10.6.0 | https://registry.npmjs.org/decimal.js/-/decimal.js-10.6.0.tgz | `3108b546bcff5d346923a82f48b2d252ca722f9088076db6d145f6b67757ad6c` |

Only CRLF was converted to LF in the upstream members before byte comparison with the inline blocks. The JavaScript includes the complete lines from `;(function (globalScope) {` through `})(this);`. The inline license comparison includes the text of the immediately preceding comment, excluding the two delimiter lines and retaining the final blank line. Only the [standalone license](LICENCE.md) omits that extra terminal blank line and ends with a single LF.

| Inline block | SHA-256 |
| --- | --- |
| JavaScript | `0bc0d6920e8852b4a2bb0cf9963b101c22f7029b42c8b12c9e27fd24021dff04` |
| License | `a0df2307b32880324fc5f42def582b5c1fa2058a30bbab90731c948241a5c7c2` |
