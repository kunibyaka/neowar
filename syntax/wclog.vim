" Test Map game log (`:Wc3TestLog`): timestamps, levels, module tags
" and file:line locations.
if exists('b:current_syntax') | finish | endif
syntax match wc3logTimestamp '^\[\d\{4\}-\d\d-\d\d[^]]*\]'
syntax match wc3logLevelError '\v<(ERROR|Error)>|panicked at|thread .+ panicked'
syntax match wc3logLevelWarn '\v<(WARN|Warning)>|warning:'
syntax match wc3logLevelInfo '\v<(INFO|Info)>'
syntax match wc3logDebug '\v<(DEBUG|TRACE|Debug)>'
syntax match wc3logModule '\v\]\s*\zs[a-z_][a-z0-9_:]*'
syntax match wc3logLocation '\v[[:alnum:]_.\-/\\]+:\d+(:\d+)?'
syntax match wc3logPanic 'thread .* panicked.*'
hi def link wc3logTimestamp Comment
hi def link wc3logLevelError ErrorMsg
hi def link wc3logLevelWarn WarningMsg
hi def link wc3logLevelInfo MoreMsg
hi def link wc3logDebug Comment
hi def link wc3logLocation Underlined
hi def link wc3logPanic ErrorMsg
let b:current_syntax = 'wclog'
