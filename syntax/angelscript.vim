if exists('b:current_syntax') | finish | endif
syntax keyword asStatement void int float double bool string array
syntax keyword asStatement class interface mixin enum funcdef const static final abstract override
syntax keyword asConditional if else while do for foreach return break continue switch case default
syntax keyword asKeyword null true false this super new
syntax match asComment "\/\/.*$" contains=@Spell
syntax region asCommentBlock start='/\*' end='\*/' contains=@Spell
syntax region asString start='"' skip='\\"' end='"'
syntax match asNumber '\v<0x[0-9a-fA-F]+>|\v<-?\d+\.\d+>|\v<-?\d+>'
syntax match asFunctionName '\v<\w+\s*\ze\('
hi def link asStatement Statement
hi def link asConditional Conditional
hi def link asKeyword Keyword
hi def link asComment Comment
hi def link asCommentBlock Comment
hi def link asString String
hi def link asNumber Number
hi def link asFunctionName Function
let b:current_syntax = 'angelscript'
