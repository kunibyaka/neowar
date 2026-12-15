" BNI: [section] headers, key=value lines, // comments; values may be
" JASS strings. Used for wc3.bni and the binary-as-text forms.
if exists('b:current_syntax') | finish | endif
syntax match bniComment '^\s*//.*$' contains=@Spell
syntax match bniSection '^\s*\[[^\]]*\]'
syntax match bniKey '^\s*[^=\[\s][^=]*\ze\s*='
syntax match bniEquals '=' containedin=ALL
syntax region bniString start='"' skip='\\"' end='"' oneline
syntax match bniNumber '\v<[-+]?\d+\.\d+>|\v<[-+]?\d+>'
hi def link bniComment Comment
hi def link bniSection Title
hi def link bniKey Identifier
hi def link bniEquals Operator
hi def link bniString String
hi def link bniNumber Number
let b:current_syntax = 'bni'
