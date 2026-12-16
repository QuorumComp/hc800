		INCLUDE	"lowlevel/hc800.i"
		INCLUDE	"lowlevel/rc800.i"
		INCLUDE	"lowlevel/uart.i"

		INCLUDE	"stdlib/string.i"
		INCLUDE	"stdlib/stream.i"

		INCLUDE	"commandline.i"
		INCLUDE	"error.i"
		INCLUDE	"filesystems.i"
		INCLUDE	"mmu.i"
		INCLUDE	"video.i"

		INCLUDE	"uart_commands.i"

HUNK_MMU	EQU	0
HUNK_END	EQU	1
HUNK_DATA	EQU	2


		SECTION "SysGetCommandLine",CODE
SysGetCommandLine:
		push	ft/bc/de

		ld	bc,ft
		ld	de,lastCommandLine

.string		ld	t,(de+)	; stepped load replaces the old add de,1
		ld	(bc+),t
		cmp	t,0
		j/eq	.done

		ld	f,t
.char		ld	t,(de+)
		ld	(bc+),t
		dj	f,.char
		j	.string

.done		popa
		reti


		SECTION "ExecuteCommandLine",CODE
SysExecuteCommandLine:
		push	bc/de

		ld	ft,bc
		ld	de,ft
		ld	bc,lastCommandLine
		jal	tokenizeCommandLine

		MDebugPrint <"KExecute activate MMU load config\n">

		ld	t,MMU_CFG_LOAD|MMU_INDEX_PUSH
		jal	MmuActivateConfig

		MDebugPrint <"KExecute load executable\n">

		ld	de,lastCommandLine
		jal	readExecutable

		MDebugPrint <"KExecute restore MMU config\n">

		push	ft
		ld	t,MMU_INDEX_POP
		jal	MmuActivateConfig
		pop	ft
		j/ne	.error

		; top of hl stack is return address

		MDebugPrint <"KExecute activate client config\n">

		ld	t,MMU_CFG_CLIENT
		jal	MmuActivateConfig

		MDebugPrint <"KExecute jump\n">

		ld	hl,0
		push	hl	;push HL for reti pop
		reti

.error		pop	bc/de	; restore the caller's BC/DE that the prologue pushed:
				; this path RETURNS, and the rings are independent, so
				; both pairs must come back off. (The success path
				; above deliberately leaves its orphans for SysExit.)
		pop	hl
		reti


		SECTION "Exit",CODE
SysExit:
		di

		ld	b,IO_ICTRL_BASE
		ld	c,IO_ICTRL_ENABLE
		ld	t,$7F
		lio	(bc+),t
		ld	c,IO_ICTRL_ENABLE
		ld	t,IO_INT_VBLANK|IO_INT_SET
		lio	(bc+),t

		ld	b,IO_VIDEO_BASE
		ld	c,IO_VIDEO_CONTROL
		ld	t,IO_VID_CTRL_P0EN
		lio	(bc+),t

		ld	c,IO_VID_PLANE0_CONTROL
		ld	t,IO_PLANE_CTRL_HIRES|IO_PLANE_CTRL_TEXT
		lio	(bc+),t

		ld	t,0
		ld	c,IO_VID_PLANE0_HSCROLLL
		lio	(bc+),t
		ld	c,IO_VID_PLANE0_HSCROLLH
		lio	(bc+),t
		ld	c,IO_VID_PLANE0_VSCROLLL
		lio	(bc+),t
		ld	c,IO_VID_PLANE0_VSCROLLH
		lio	(bc+),t

		ld	t,MMU_CFG_KERNEL
		jal	MmuActivateConfig
		jal	MmuInitialize

		jal	InitializePalette

		ei

		; SysExit's resume contract: the pops below assume a KExecute-launched
		; client context — the HL ring orphans left by SysExecuteCommandLine's
		; success path (ld hl,0 / push hl / reti) are what the three pops reach
		; back through, landing on the launching kernel command loop's resume
		; address. A KExit from any foreign context pops unrelated cells and
		; reti lands on garbage: foreign-context KExit is NOT supported.
		pop	bc/de

		pop	hl	; discard KVector saved hl

		pop	hl	; discard hl saved by SYS
		pop	hl	; pop return address

		ld	f,FLAGS_Z	; signal ok
		reti


; -- Inputs:
; --   de - commandline
		SECTION "readExecutable",CODE
readExecutable:
		push	bc/de/hl

		ld	ft,de
		ld	bc,exeFileHandle
		jal	FileOpen
		j/eq	.opened_file

		; try the search path
		exg	ft,de
		exg	ft,bc	; bc = commandline
		ld	ft,SearchPath
		ld	e,(ft+)
		sub	ft,1		; keep the pointer: it becomes the destination below
		push	de	; save search path length
		ld	de,ft

		jal	StringAppendString

		ld	ft,de
		ld	bc,exeFileHandle
		jal	FileOpen

		; save return result and restore search path length
		push	ft
		ld	ft,de
		pop	de
		ld	(ft+),e
		pop	ft

		j/ne	.error

.opened_file
		jal	readFile
		j/ne	.error

		push	ft
		ld	ft,bc
		jal	FileClose
		popa
		j	(hl)

.error		pop	bc/de/hl
		j	(hl)


; -- Inputs:
; --   bc - file handle
		SECTION "ReadFile",CODE
readFile:	push	bc/de/hl

		jal	readHeader
		j/ne	.error

.next_hunk	jal	readHunk
		j/eq	.next_hunk
		cmp	t,ERROR_SUCCESS

.error		pop	bc/de/hl
		j	(hl)


; -- Inputs:
; --   bc - file handle
		SECTION "ReadHunk",CODE
readHunk:
		push	bc/de/hl

		jal	FileReadByte	; hunk type
		j/ne	.exit

		ld	e,t		; e = hunk type

		jal	FileReadByte
		j/ne	.exit
		ld	d,t
		jal	FileReadByte
		j/ne	.exit

		exg	f,t
		ld	t,d		; ft = length

		exg	ft,de

		cmp	t,HUNK_MMU
		j/ne	.not_mmu
		jal	readHunkMmu
		j	.exit
.not_mmu
		cmp	t,HUNK_END
		j/ne	.not_end
		ld	t,ERROR_SUCCESS
		ld	f,FLAGS_NZ
		j	.exit
.not_end

		cmp	t,HUNK_DATA
		j/ne	.not_data
		jal	readHunkData
		j	.exit
.not_data
		; unknown hunk
		ld	ft,de
		jal	FileSkip

		ld	t,ERROR_SUCCESS
		ld	f,FLAGS_Z

.exit		pop	bc/de/hl
		j	(hl)

; -- Inputs:
; --   bc - file handle
; --   de - hunk length
		SECTION "ReadHunkData",CODE
readHunkData:
		push	bc/de/hl

		jal	FileReadByte
		j/ne	.exit

		; set data bank

		push	ft
		ld	h,IO_MMU_BASE
		ld	l,IO_MMU_UPDATE_INDEX
		ld	t,MMU_CFG_LOAD
		lio	(hl+),t
		pop	ft
		add	l,IO_MMU_DATA_BANK3-IO_MMU_UPDATE_INDEX-1
		lio	(hl+),t

		MDebugMemory exeFileHandle,file_SIZEOF

		; load data

		sub	de,1
		ld	ft,de	; bytes to read
		ld	de,$4000
		jal	FileRead

.exit		pop	bc/de/hl
		j	(hl)


; -- Read MMU hunk
; -- Inputs:
; --   bc - file handle
readHunkMmu:
		push	bc/de/hl

		ld	ft,MMU_CONFIG_SIZE
		ld	de,mmuConfig
		jal	FileRead
		j/ne	.error

		ld	t,(de)		; DE must stay: MmuSetConfigData reads the config through it
		or	t,MMU_CFG_SYS_HARVARD
		ld	(de),t

		ld	t,MMU_CFG_CLIENT
		jal	MmuSetConfigData

.error		pop	bc/de/hl
		j	(hl)


; -- Read header and check if it is 'NP'
; -- Inputs:
; --   bc - file handle
readHeader:
		push	de/hl

		jal	FileReadByte
		MDebugRegisters
		j/ne	.exit
		ld	d,t
		jal	FileReadByte
		MDebugRegisters
		j/ne	.exit
		ld	e,t

		MDebugRegisters
		sub	de,'NP'
		tst	de
		ld	t,ERROR_FORMAT

.exit		pop	de/hl
		j	(hl)

; --
; -- Copy and tokenize command line in place
; --
; -- Inputs:
; --   bc - command line destination (list of strings)
; --   de - command line source (Pascal string)
; --
tokenizeCommandLine:
		pusha

		ld	t,(de+)
		ld	l,t		; l = string length

		cmp	l,0
		j/eq	.arguments_done
.skip_spaces	ld	t,(de+)	; stepped load replaces the old add de,1
		cmp	t,' '
		j/ne	.skipped_spaces
		dj	l,.skip_spaces
		j	.arguments_done

.skipped_spaces	sub	de,1	; undo the step: the copy loop starts at the first char
		push	bc
		ld	t,0
		ld	(bc+),t

.copy_chars	ld	t,(de+)	; stepped load replaces the old add de,1
		cmp	t,' '
		j/eq	.set_gap
		ld	(bc+),t
		dj	l,.copy_chars
		j	.set_length

.set_gap	sub	l,1	; the gap's first space costs a count, as the old re-read did
.set_length	ld	ft,bc
		swap	bc
		sub	ft,bc
		sub	ft,1
		ld	(bc),t
		swap	bc
		cmp	l,0
		j/nz	.skip_spaces

		swap	bc
		pop	bc

.arguments_done	ld	t,0
		ld	(bc+),t

		popa
		j	(hl)


		SECTION	"CommandlineVars",BSS
exeFileHandle	DS	file_SIZEOF
mmuConfig	DS	MMU_CONFIG_SIZE
lastCommandLine	DS	STRING_SIZE

SearchPath	DS	STRING_SIZE
