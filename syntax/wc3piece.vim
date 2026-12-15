" Custom-script piece buffers (wc3code:): highlighted as the JASS
" they are (the server analyzes the whole war3map.wct, not the piece).
if exists('b:current_syntax') | finish | endif
syntax include @Wc3Piece syntax/jass.vim
unlet! b:current_syntax
let b:current_syntax = 'wc3piece'
