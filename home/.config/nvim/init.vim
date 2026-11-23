language en_US.utf8

" typo fixer 
command! WQ wq
command! Wq wq
command! W w
command! Q q

" sudo write: neovim's :! has no tty, so plain `:w !sudo tee %` can't prompt.
" Ask for the password in the cmdline, validate sudo with it, then write.
function! SudoWrite() abort
  call system('sudo -n true')
  if v:shell_error
    let l:pw = inputsecret('[sudo] password for ' . $USER . ': ')
    call system('sudo -S -v', l:pw . "\n")
    if v:shell_error
      echohl ErrorMsg | echo 'sudo: authentication failed' | echohl None
      return 0
    endif
  endif
  execute 'silent write !sudo -n tee ' . shellescape(expand('%:p')) . ' >/dev/null'
  if v:shell_error
    echohl ErrorMsg | echo 'sudo tee failed' | echohl None
    return 0
  endif
  setlocal nomodified
  echo 'Written with sudo: ' . expand('%:p')
  return 1
endfunction

function! SudoWriteQuit() abort
  if SudoWrite()
    q!
  endif
endfunction

cnoreabbrev w!! call SudoWrite()
cnoreabbrev wq!! call SudoWriteQuit()
cnoreabbrev W!! call SudoWrite()
cnoreabbrev Wq!! call SudoWriteQuit()
cnoreabbrev WQ!! call SudoWriteQuit()

" scrolling
set mouse=a
map <ScrollWheelUp> <C-Y>
map <S-ScrollWheelUp> <C-U>
map <ScrollWheelDown> <C-E>
map <S-ScrollWheelDown> <C-D>

" copy paste
vmap <C-c> "+yi
vmap <C-x> "+c
vmap <C-v> c<ESC>"+p
imap <C-v> <C-r><C-o>+
