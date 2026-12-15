" neowar fallback syntax for JASS/vJASS (server semantic tokens are
" primary; this covers editing with no wc3 server running).
if exists('b:current_syntax') | finish | endif

syntax keyword jassStatement call set local returns takes globals endglobals function
syntax keyword jassStatement native constant type extends
syntax keyword jassConditional if then else elseif endif
syntax keyword jassRepeat loop endloop exitwhen return
syntax keyword jassKeyword library scope struct interface module enum operator
syntax keyword jassKeyword initializer private public static abstract key
syntax keyword jassType integer real boolean string code handle unit item widget
syntax keyword jassConstant true false null
syntax match jassComment "//.*$" contains=@Spell
syntax region jassString start='"' skip='\\"' end='"'
syntax match jassNumber '\v<0x[0-9a-fA-F]+>|\v<-?\d+\.\d+([eE][+-]?\d+)?>|\v<-?\d+>'
syntax match jassRawcode "'[^']*'"
syntax keyword jassPredefined DATE TIME COUNTER DEBUG FUNCNAME WAR3VER
syntax match jassDirective '^\s*//!\s*\w\+.*'
syntax match jassTextmacro 'runtextmacro\s\+\w\+'
syntax match jassFunctionName '\v<function\s+\zs\w+'
hi def link jassStatement Statement
hi def link jassConditional Conditional
hi def link jassRepeat Repeat
hi def link jassKeyword Keyword
hi def link jassType Type
hi def link jassConstant Constant
hi def link jassComment Comment
hi def link jassString String
hi def link jassNumber Number
hi def link jassRawcode String
hi def link jassPredefined Macro
hi def link jassDirective PreProc
hi def link jassTextmacro Macro
hi def link jassFunctionName Function
let b:current_syntax = 'jass'
