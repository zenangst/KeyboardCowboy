import Commands
import Testing

@Test(arguments: ["", "\""])
func `backtick substitutions use their own quoting context`(_ quote: String) {
  let source = "\(quote)`printf '%s' '$FILEPATH' \"$FILE\" $DIRECTORY`\(quote) '$PASTEBOARD'"
  #expect(Command.ContextVariable.referenced(inShell: source) == [.file, .directory])
  #expect(Command.ContextVariable.referenced(inShell: "\(quote)`printf '%s' '$FILEPATH'`\(quote)").isEmpty)
}

@Test func `backticks restore outer quotes and honor substitution escapes`() {
  #expect(Command.ContextVariable.referenced(inShell: #""`echo '$FILE'`'$DIRECTORY'""#) == [.directory])
  #expect(Command.ContextVariable.referenced(inShell: #"`echo \\$FILE \$DIRECTORY`"#) == [.directory])
  #expect(Command.ContextVariable.referenced(inShell: #""\`echo '$FILE'\`""#) == [.file])
  #expect(Command.ContextVariable.referenced(inShell: "cat <<EOF\n`echo '$FILE'` '$DIRECTORY'\nEOF") == [.directory])
}

@Test(arguments: ["", "\""])
func `shell identifiers span unescaped line continuations`(_ quote: String) {
  let split = "$FILE\\\nPATH"
  #expect(Command.ContextVariable.referenced(inShell: "\(quote)\(split)_SUFFIX\(quote)").isEmpty)
  #expect(Command.ContextVariable.referenced(inShell: "\(quote)\(split)\(quote)") == [.filePath])
  #expect(Command.ContextVariable.referenced(inShell: "\(quote)$\\\nFI\\\nLE\\\n\\\n2\(quote)").isEmpty)
  #expect(Command.ContextVariable.referenced(inShell: "\(quote)$FILE\\\\\nPATH\(quote)") == [.file])
  #expect(Command.ContextVariable.referenced(in: split) == [.file])
}

@Test(arguments: [
  #"'$FILEPATH'"#, #"\$FILEPATH"#, #""\$FILEPATH""#, #"\\\$FILEPATH"#,
  #"$$FILEPATH"#, "printf ok # $FILEPATH",
  #""$(printf '%s' '$FILEPATH')""#, #"$'it\'s $FILEPATH'"#,
])
func `literal dollars do not request shell context`(_ source: String) {
  #expect(Command.ContextVariable.referenced(inShell: source).isEmpty)
}

@Test(arguments: ["'EOF'", "\"EOF\"", "\\EOF", "E'O'F"])
func `quoted here documents suppress expansion only until the exact terminator`(_ delimiter: String) {
  let source = "cat <<\(delimiter) $FILE\nEOF extra\n$FILEPATH\nEOF\nprintf \"$DIRECTORY\""
  #expect(Command.ContextVariable.referenced(inShell: source) == [.file, .directory])
}

@Test(arguments: ["<\\\n<", "<\\\n\\\n<", "<\\\n<\\\n-"])
func `continued redirections preserve here document expansion rules`(_ op: String) {
  let end = op.hasSuffix("-") ? "\tEOF" : "EOF"
  let literal = "cat \(op)'EOF'\n$FILEPATH\n\(end)\necho $FILE"
  let expanding = "cat \(op)EOF\n'$FILEPATH'\n\(end)\necho '$FILE'"
  #expect(Command.ContextVariable.referenced(inShell: literal) == [.file])
  #expect(Command.ContextVariable.referenced(inShell: expanding) == [.filePath])
}

@Test(arguments: ["\\\n  ", "\\\n\t", " \\\n\t\\\n  "])
func `tab stripping accepts continued delimiter indentation`(_ gap: String) {
  let literal = "cat <<-\(gap)'EOF'\n\t$FILEPATH\n\tEOF\necho $FILE"
  let expanding = "cat <<-\(gap)EOF\n\t'$FILEPATH'\n\tEOF\necho '$FILE'"
  #expect(Command.ContextVariable.referenced(inShell: literal) == [.file])
  #expect(Command.ContextVariable.referenced(inShell: expanding) == [.filePath])
}

@Test(arguments: ["E\\\nOF", "E\\\nO\\\nF", "\\\nEOF", "EOF\\\n"])
func `only expanding bodies join continued terminators`(_ end: String) {
  let expanding = "cat <<-EOF\n\t$FILE\n\t\(end)\necho '$FILEPATH'"
  let literal = "cat <<-'EOF'\n\t\(end)\n$DIRECTORY\n\tEOF\necho $FILE"
  #expect(Command.ContextVariable.referenced(inShell: expanding) == [.file])
  let expected: Set<Command.ContextVariable> = end == "\\\nEOF" ? [.directory, .file] : [.file]
  #expect(Command.ContextVariable.referenced(inShell: literal) == expected)
}

@Test func `escaped backslashes do not join terminators`() {
  let source = "cat <<EOF\nE\\\\\nOF\n'$FILEPATH'\nEOF\necho '$FILE'"
  #expect(Command.ContextVariable.referenced(inShell: source) == [.filePath])
}

@Test func `here documents expand in order and treat quotes and hashes as body text`() {
  let source = "cat <<-'ONE' << TWO\n\t$FILEPATH\n\tONE\n'$FILE' # $DIRECTORY \\$EXTENSION\nTWO\n$FILENAME"
  #expect(Command.ContextVariable.referenced(inShell: source) == [.file, .directory, .filename])
  #expect(Command.ContextVariable.referenced(inShell: "cat <<< '$FILE'\n$FILEPATH") == [.filePath])
  #expect(Command.ContextVariable.referenced(inShell: "cat <\\\n<\\\n< '$FILE'\n$FILEPATH") == [.filePath])
  #expect(Command.ContextVariable.referenced(inShell: "echo $((1 << 2))\ncat <<'END'\n$FILEPATH\nEND").isEmpty)
  #expect(Command.ContextVariable.referenced(inShell: "cat <<END\n$(printf '%s' '$FILEPATH') $FILE\nEND") == [.file])
}

@Test func `shell quotes and escapes only affect their own references`() {
  let source = #"""
  printf '%s' '$FILEPATH' "$FILE" \$DIRECTORY "\\$FILENAME" # $SELECTED_TEXT
  printf '%s' "'$EXTENSION'" \\'$PASTEBOARD' $CURRENT_WORKING_DIRECTORY
  """#
  #expect(Command.ContextVariable.referenced(inShell: source) == [
    .file,
    .filename,
    .fileExtension,
    .currentWorkingDirectory,
  ])
  #expect(Command.ContextVariable.referenced(in: #"'$FILEPATH' \$DIRECTORY"#) == [.filePath, .directory])
}
