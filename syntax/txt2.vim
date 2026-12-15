if exists('b:current_syntax') | finish | endif
syntax match txt2Comment '^\s*//.*$' contains=@Spell
syntax region txt2Block start='((' end='))' contains=txt2Keyword
syntax match txt2Keyword '((\(\(code\|layout\|cut\|table\|center\|warn\|quote\|right\|list\|spoiler\)\|\(код\|верстка\|кат\|таблица\|центр\|предупреждение\|цитата\|список\|спойлер\))\)' contained
syntax match txt2Link 'https\?://[^ \t]*'
syntax match txt2Heading '^\s*==.*==\s*$'
hi def link txt2Comment Comment
hi def link txt2Keyword PreProc
hi def link txt2Link Underlined
hi def link txt2Heading Title
let b:current_syntax = 'txt2'
