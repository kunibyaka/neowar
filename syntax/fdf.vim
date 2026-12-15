if exists('b:current_syntax') | finish | endif
syntax match fdfComment '\/\/.*$' contains=@Spell
syntax match fdfName '\v<^\s*\zs[A-Za-z_][A-Za-z0-9_]*\ze\s*(\{|")' 
syntax match fdfProperty '\v<^\s*\zs[A-Za-z_][A-Za-z0-9_]*\ze\s+[^\s{]' 
syntax region fdfString start='"' skip='\\"' end='"'
syntax match fdfNumber '\v<-?\d+\.\d+f?>|\v<-?\d+>'
syntax match fdfBrace '[{}]'
hi def link fdfComment Comment
hi def link fdfName Keyword
hi def link fdfProperty Identifier
hi def link fdfString String
hi def link fdfNumber Number
hi def link fdfBrace Delimiter
let b:current_syntax = 'fdf'
