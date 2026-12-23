#!/bin/bash
# manual static build of bluez 5.43 btmon + btmgmt (no libtool, no glib; readline stubbed: non-interactive only)
set -u
B=/tmp/w13/bluez-5.43; O=/tmp/w13/bz-obj; CC=/home/zeno.guest/zigcc-rv32
rm -rf $O; mkdir -p $O/rl/readline
cat > $O/rl/readline/readline.h <<'H'
/* stub: bluez client/display.c needs these for its interactive prompt; btmgmt is used non-interactively here */
#define RL_STATE_DONE 0x1000000
#define RL_ISSTATE(x) (rl_readline_state & (x))
extern unsigned long rl_readline_state;
extern int rl_point, rl_end, rl_attempted_completion_over; extern char *rl_line_buffer, *rl_prompt; extern void (*rl_completion_display_matches_hook)(char **, int, int);
typedef char **rl_completion_func_t(const char *, int, int);
extern rl_completion_func_t *rl_attempted_completion_function;
void rl_save_prompt(void); void rl_restore_prompt(void); int rl_replace_line(const char *, int);
void rl_redisplay(void); int rl_forced_update_display(void); int rl_on_new_line(void); int rl_crlf(void);
int rl_message(const char *, ...); int rl_clear_message(void); int rl_insert_text(const char *);
void rl_callback_handler_install(const char *, void (*)(char *)); void rl_callback_read_char(void); void rl_callback_handler_remove(void);
char **rl_completion_matches(const char *, char *(*)(const char *, int)); int rl_set_prompt(const char *);
int rl_delete_text(int, int); char *rl_copy_text(int, int); int rl_bind_key(int, int (*)(int, int)); int rl_insert(int, int); extern int rl_erase_empty_line;
H
cat > $O/rl/readline/history.h <<'H'
void add_history(const char *);
H
cat > $O/rl/rlstub.c <<'C'
#include <readline/readline.h>
#include <readline/history.h>
#include <stddef.h>
unsigned long rl_readline_state; int rl_point, rl_end, rl_erase_empty_line, rl_attempted_completion_over; char *rl_line_buffer = "", *rl_prompt = ""; void (*rl_completion_display_matches_hook)(char **, int, int); rl_completion_func_t *rl_attempted_completion_function;
void rl_save_prompt(void){} void rl_restore_prompt(void){} int rl_replace_line(const char *a, int b){(void)a;(void)b;return 0;}
void rl_redisplay(void){} int rl_forced_update_display(void){return 0;} int rl_on_new_line(void){return 0;} int rl_crlf(void){return 0;}
int rl_message(const char *f, ...){(void)f;return 0;} int rl_clear_message(void){return 0;} int rl_insert_text(const char *t){(void)t;return 0;}
void rl_callback_handler_install(const char *p, void (*h)(char *)){(void)p;(void)h;} void rl_callback_read_char(void){} void rl_callback_handler_remove(void){}
char **rl_completion_matches(const char *t, char *(*g)(const char *, int)){(void)t;(void)g;return NULL;} int rl_set_prompt(const char *p){(void)p;return 0;}
int rl_delete_text(int a, int b){(void)a;(void)b;return 0;} char *rl_copy_text(int a, int b){(void)a;(void)b;return NULL;} int rl_bind_key(int k, int (*f)(int, int)){(void)k;(void)f;return 0;} int rl_insert(int a,int b){(void)a;(void)b;return 0;}
void add_history(const char *l){(void)l;}
C
cd $B
CF="-Os -ffunction-sections -fdata-sections -DHAVE_CONFIG_H -DVERSION=\"5.43\" -I. -Ilib -Isrc -I$O/rl -Wno-everything"
compile() { for f in "$@"; do o=$O/$(echo $f | tr / _).o; $CC $CF -c $f -o $o || return 1; done; }
SHARED="src/shared/btsnoop.c src/shared/mainloop.c src/shared/util.c src/shared/queue.c src/shared/io-mainloop.c src/shared/timeout-mainloop.c src/shared/mgmt.c src/shared/hci.c src/shared/crypto.c src/shared/ecc.c src/shared/ringbuf.c src/shared/hci-crypto.c"
LIB="lib/bluetooth.c lib/hci.c lib/sdp.c lib/uuid.c"
compile $SHARED $LIB monitor/*.c tools/btmgmt.c src/uuid-helper.c client/display.c $O/rl/rlstub.c || { echo "compile failed"; exit 1; }
objs() { for f in "$@"; do echo $O/$(echo $f | tr / _).o; done; }
$CC -static -s -Wl,--gc-sections -o $O/btmon $(objs monitor/*.c $SHARED $LIB) 2>&1 | grep -E "undefined|error" | head -20
$CC -static -s -Wl,--gc-sections -o $O/btmgmt $(objs tools/btmgmt.c src/uuid-helper.c client/display.c $SHARED $LIB) $(objs $O/rl/rlstub.c) 2>&1 | grep -E "undefined|error" | head -20
ls -la $O/btmon $O/btmgmt 2>&1
for t in btmon btmgmt; do [ -f $O/$t ] && { cp $O/$t /tmp/w13/$t; ls -la /tmp/w13/$t | awk "{print \$5, \$9}"; }; done
