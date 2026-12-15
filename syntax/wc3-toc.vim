if exists('b:current_syntax') | finish | endif
syntax match tocPath '.*' 
syntax match tocComment '^\s*//.*$' contains=@Spell
hi def link tocPath String
hi def link tocComment Comment
let b:current_syntax = 'wc3-toc'
