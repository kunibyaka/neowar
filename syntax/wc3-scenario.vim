" Scenario files (`:Wc3GamePlay`): a step per line, `<when> <what>`.
if exists('b:current_syntax') | finish | endif
syntax match scenarioComment '^\s*//.*$' contains=@Spell
syntax match scenarioTime '\v^\s*\zs\d+(\.\d+)?(m?s)\ze\s'
syntax match scenarioNumber '\v<-?\d+(\.\d+)?>'
syntax keyword scenarioVerb shot click rclick dclick move drag wheel key chord type state
syntax keyword scenarioKey F1 F2 F3 F4 F5 F6 F7 F8 F9 F10 F11 F12 Esc Enter Space Tab Backspace
  \ Left Up Right Down Shift Ctrl Alt
syntax match scenarioString '"[^"]*"'
syntax region scenarioText start='^\s*\d\S*\s\+type\s' end='$' contains=scenarioTime,scenarioNumber
hi def link scenarioComment Comment
hi def link scenarioTime Number
hi def link scenarioNumber Number
hi def link scenarioVerb Keyword
hi def link scenarioKey Constant
hi def link scenarioString String
hi def link scenarioText String
let b:current_syntax = 'wc3-scenario'
