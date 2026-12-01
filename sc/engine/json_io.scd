// analysis-and-descriptors — Strict Typed JSON Parser & Pretty Serializer (sclang)
//
// SuperCollider's built-in `parseYAML` returns numbers and booleans as Strings,
// and sclang ships no native JSON serializer. This lightweight RFC 8259 module
// preserves exact JSON types (Integer, Float, Boolean, Nil, String, Array, Dictionary)
// and emits deterministic, pretty-printed JSON validated by `python3 -m json.tool`.

(
~adJsonParse = { |str|
	var len = str.size;
	var pos = 0;
	var skipWS, parseValue, parseObject, parseArray, parseString, parseNumber, parseLiteral;
	var hexVal;

	hexVal = { |ch|
		var a = ch.ascii;
		if ((a >= 48) and: { a <= 57 }) {
			a - 48
		} {
			if ((a >= 65) and: { a <= 70 }) {
				a - 55
			} {
				if ((a >= 97) and: { a <= 102 }) {
					a - 87
				} {
					Error("JSON: invalid hex digit at pos " ++ pos).throw;
				}
			}
		}
	};

	skipWS = {
		while {
			(pos < len) and: {
				var c = str[pos];
				(c == $ ) or: { c == $\t } or: { c == $\n } or: { c == $\r }
			}
		} {
			pos = pos + 1;
		};
	};

	parseString = {
		var out = "";
		var done = false;
		if (str[pos] != $") { Error("JSON: expected '\"' at pos " ++ pos).throw };
		pos = pos + 1;
		while { (pos < len) and: { done.not } } {
			var c = str[pos];
			if (c == $") {
				pos = pos + 1;
				done = true;
			} {
				if (c == $\\) {
					var esc;
					pos = pos + 1;
					if (pos >= len) { Error("JSON: unterminated escape").throw };
					esc = str[pos];
					pos = pos + 1;
					out = out ++ switch (esc,
						$", "\"",
						$\\, "\\",
						$/, "/",
						$b, 8.asAscii.asString,
						$f, 12.asAscii.asString,
						$n, "\n",
						$r, "\r",
						$t, "\t",
						$u, {
							var code;
							if ((pos + 4) > len) { Error("JSON: truncated \\u escape").throw };
							code = (hexVal.value(str[pos]) * 4096)
								+ (hexVal.value(str[pos + 1]) * 256)
								+ (hexVal.value(str[pos + 2]) * 16)
								+ hexVal.value(str[pos + 3]);
							pos = pos + 4;
							if (code < 128) { code.asAscii.asString } { "?" }
						},
						{ Error("JSON: invalid escape \\" ++ esc ++ " at pos " ++ pos).throw }
					);
				} {
					out = out ++ c.asString;
					pos = pos + 1;
				};
			};
		};
		if (done.not) { Error("JSON: unterminated string").throw };
		out
	};

	parseNumber = {
		var start = pos;
		var isFloat = false;
		var slice;
		if ((pos < len) and: { str[pos] == $- }) { pos = pos + 1 };
		while { (pos < len) and: { str[pos].isDecDigit } } { pos = pos + 1 };
		if ((pos < len) and: { str[pos] == $. }) {
			isFloat = true;
			pos = pos + 1;
			while { (pos < len) and: { str[pos].isDecDigit } } { pos = pos + 1 };
		};
		if ((pos < len) and: { (str[pos] == $e) or: { str[pos] == $E } }) {
			isFloat = true;
			pos = pos + 1;
			if ((pos < len) and: { (str[pos] == $+) or: { str[pos] == $- } }) { pos = pos + 1 };
			while { (pos < len) and: { str[pos].isDecDigit } } { pos = pos + 1 };
		};
		slice = str.copyRange(start, pos - 1);
		if (slice.isEmpty) { Error("JSON: expected number at pos " ++ start).throw };
		if (isFloat) { slice.asFloat } { slice.asInteger }
	};

	parseArray = {
		var arr = List.new;
		var done = false;
		pos = pos + 1; // skip '['
		skipWS.value;
		if ((pos < len) and: { str[pos] == $] }) {
			pos = pos + 1;
			done = true;
		};
		while { done.not } {
			arr.add(parseValue.value);
			skipWS.value;
			if (pos >= len) { Error("JSON: unterminated array").throw };
			if (str[pos] == $,) {
				pos = pos + 1;
				skipWS.value;
			} {
				if (str[pos] == $]) {
					pos = pos + 1;
					done = true;
				} {
					Error("JSON: expected ',' or ']' in array at pos " ++ pos).throw;
				};
			};
		};
		arr.asArray
	};

	parseObject = {
		var dict = Dictionary.new;
		var done = false;
		pos = pos + 1; // skip '{'
		skipWS.value;
		if ((pos < len) and: { str[pos] == $} }) {
			pos = pos + 1;
			done = true;
		};
		while { done.not } {
			var k, v;
			skipWS.value;
			k = parseString.value;
			skipWS.value;
			if ((pos >= len) or: { str[pos] != $: }) {
				Error("JSON: expected ':' after key '" ++ k ++ "' at pos " ++ pos).throw;
			};
			pos = pos + 1;
			v = parseValue.value;
			dict[k] = v;
			skipWS.value;
			if (pos >= len) { Error("JSON: unterminated object").throw };
			if (str[pos] == $,) {
				pos = pos + 1;
			} {
				if (str[pos] == $}) {
					pos = pos + 1;
					done = true;
				} {
					Error("JSON: expected ',' or '}' in object at pos " ++ pos).throw;
				};
			};
		};
		dict
	};

	parseLiteral = { |word, val|
		var endIdx = pos + word.size - 1;
		if ((endIdx < len) and: { str.copyRange(pos, endIdx) == word }) {
			pos = pos + word.size;
			val
		} {
			Error("JSON: unexpected token at pos " ++ pos).throw;
		}
	};

	parseValue = {
		var c;
		skipWS.value;
		if (pos >= len) { Error("JSON: unexpected end of input").throw };
		c = str[pos];
		if (c == ${) {
			parseObject.value
		} {
			if (c == $[) {
				parseArray.value
			} {
				if (c == $") {
					parseString.value
				} {
					if (c == $t) {
						parseLiteral.value("true", true)
					} {
						if (c == $f) {
							parseLiteral.value("false", false)
						} {
							if (c == $n) {
								parseLiteral.value("null", nil)
							} {
								if ((c == $-) or: { c.isDecDigit }) {
									parseNumber.value
								} {
									Error("JSON: unexpected char '" ++ c ++ "' at pos " ++ pos).throw;
								}
							}
						}
					}
				}
			}
		}
	};

	{
		var res = parseValue.value;
		skipWS.value;
		if (pos < len) { Error("JSON: trailing characters at pos " ++ pos).throw };
		res
	}.value
};

~adJsonStringify = { |obj, indent = 2|
	var escapeStr, fmt;

	escapeStr = { |s|
		var out = "\"";
		s.asString.do { |c|
			out = out ++ switch (c,
				$", "\\\"",
				$\\, "\\\\",
				$\n, "\\n",
				$\r, "\\r",
				$\t, "\\t",
				{ c.asString }
			);
		};
		out ++ "\""
	};

	fmt = { |val, depth|
		var pad = if (indent > 0) { String.fill(depth * indent, $ ) } { "" };
		var padInner = if (indent > 0) { String.fill((depth + 1) * indent, $ ) } { "" };
		var nl = if (indent > 0) { "\n" } { "" };
		var sep = if (indent > 0) { ": " } { ":" };

		if (val.isNil) {
			"null"
		} {
			if (val === true) {
				"true"
			} {
				if (val === false) {
					"false"
				} {
					if (val.isKindOf(Integer)) {
						val.asString
					} {
						if (val.isKindOf(Float)) {
							if (val.isNaN or: { val == inf } or: { val == -inf }) {
								"null"
							} {
								val.asString
							}
						} {
							if (val.isKindOf(String) or: { val.isKindOf(Symbol) }) {
								escapeStr.value(val)
							} {
								if (val.isKindOf(Dictionary)) {
									var keys = val.keys.asArray.collect(_.asString).sort;
									if (keys.isEmpty) {
										"{}"
									} {
										var pairs = keys.collect { |kStr|
											var rawVal = val[kStr] ?? { val[kStr.asSymbol] };
											padInner ++ escapeStr.value(kStr) ++ sep ++ fmt.value(rawVal, depth + 1)
										};
										"{" ++ nl ++ pairs.join("," ++ nl) ++ nl ++ pad ++ "}"
									}
								} {
									if (val.isKindOf(SequenceableCollection)) {
										if (val.isEmpty) {
											"[]"
										} {
											var items = val.collect { |item|
												padInner ++ fmt.value(item, depth + 1)
											};
											"[" ++ nl ++ items.join("," ++ nl) ++ nl ++ pad ++ "]"
										}
									} {
										escapeStr.value(val.asString)
									}
								}
							}
						}
					}
				}
			}
		}
	};

	fmt.value(obj, 0)
};

~adJsonReadFile = { |path|
	var content = File.readAllString(path);
	if (content.isNil) { Error("JSON: unable to read file: " ++ path).throw };
	~adJsonParse.value(content)
};

~adJsonWriteFile = { |path, obj, indent = 2|
	var json = ~adJsonStringify.value(obj, indent) ++ "\n";
	File.use(path, "w", { |f| f.write(json) });
	path
};
)
