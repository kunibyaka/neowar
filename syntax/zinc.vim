if exists('b:current_syntax') | finish | endif
syntax include @JASS syntax/jass.vim
unlet! b:current_syntax
syntax keyword zincStatement void int float bool string struct interface class extends
syntax keyword zincStatement library scope module private public static final const
syntax keyword zincConditional if else else if while return break continue for foreach in
syntax keyword zincOperator new this super true false null
syntax match zincComment "\/\/.*$" contains=@Spell
syntax region zincString start='"' skip='\\"' end='"'
syntax match zincNumber '\v<0x[0-9a-fA-F]+>|\v<-?\d+\.\d+>|\v<-?\d+>'
syntax match zincDirective '^\s*//!\s*\w\+.*'
syntax match zincFunctionName '\v<\w+\s*\ze\('
hi def link zincStatement Statement
hi def link zincConditional Conditional
hi def link zincOperator Operator
hi def link zincComment Comment
hi def link zincString String
hi def link zincNumber Number
hi def link zincDirective PreProc
hi def link zincFunctionName Function
let b:current_syntax = 'zinc'
