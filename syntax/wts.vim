if exists('b:current_syntax') | finish | endif
syntax match wtsComment '^\s*//.*$' contains=@Spell
syntax match wtsHeader '^STRING\s\+\d\+' 
syntax region wtsString start='^"' end='^"' contains=wtsColor
syntax match wtsColor '|c[0-9a-fA-F]\{8}\||[rn]' contained
hi def link wtsComment Comment
hi def link wtsHeader Title
hi def link wtsString String
hi def link wtsColor SpecialChar
let b:current_syntax = 'wts'
