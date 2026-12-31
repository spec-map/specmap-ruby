#include <ruby.h>
#include <ruby/debug.h>
#include <ruby/encoding.h>
#include <ruby/st.h>

#include <stdbool.h>
#include <string.h>

#define MAX_IGNORED 32
#define CALL_EVENTS (RUBY_EVENT_CALL | RUBY_EVENT_B_CALL)
#define COMPILE_AND_RAISE_EVENTS (RUBY_EVENT_SCRIPT_COMPILED | RUBY_EVENT_RAISE)

struct watched {
  VALUE relative;
  VALUE tracepoint;
  unsigned long seen_epoch;
  unsigned long called_epoch;
};

struct native {
  char *root;
  long root_length;
  char *ignored[MAX_IGNORED];
  long ignored_length[MAX_IGNORED];
  int ignored_count;
  VALUE tracer;
  VALUE seen;
  VALUE compiled;
  VALUE called;
  VALUE loaded;
  st_table *noted;
  struct watched **watched;
  long watched_count;
  long watched_capacity;
  unsigned long seen_epoch;
  unsigned long called_epoch;
  VALUE tracepoint;
  bool started;
};

struct call_arguments {
  VALUE receiver;
  ID method;
  VALUE argument;
};

struct enable_arguments {
  VALUE tracepoint;
  VALUE iseq;
};

static ID id_note_call;
static ID id_note_class;
static ID id_absolute_path;
static ID id_path;
static ID id_enable;
static ID id_target;

static struct native *state;

static int mark_noted(st_data_t key, st_data_t value, st_data_t unused) {
  rb_gc_mark((VALUE)key);
  return ST_CONTINUE;
}

static void native_mark(void *pointer) {
  struct native *native = pointer;
  rb_gc_mark(native->tracer);
  rb_gc_mark(native->seen);
  rb_gc_mark(native->compiled);
  rb_gc_mark(native->called);
  rb_gc_mark(native->loaded);
  rb_gc_mark(native->tracepoint);
  for (long index = 0; index < native->watched_count; index++) {
    rb_gc_mark(native->watched[index]->relative);
    rb_gc_mark(native->watched[index]->tracepoint);
  }
  if (native->noted) st_foreach(native->noted, mark_noted, 0);
}

static void native_free(void *pointer) {
  struct native *native = pointer;
  xfree(native->root);
  for (int index = 0; index < native->ignored_count; index++) xfree(native->ignored[index]);
  for (long index = 0; index < native->watched_count; index++) xfree(native->watched[index]);
  xfree(native->watched);
  if (native->noted) st_free_table(native->noted);
  xfree(native);
}

static size_t native_size(const void *pointer) {
  return sizeof(struct native);
}

static const rb_data_type_t native_type = {
    .wrap_struct_name = "specmap_native",
    .function = {.dmark = native_mark, .dfree = native_free, .dsize = native_size},
    .flags = RUBY_TYPED_FREE_IMMEDIATELY};

static char *copy_bytes(VALUE text) {
  long length = RSTRING_LEN(text);
  char *copy = ALLOC_N(char, length + 1);
  memcpy(copy, RSTRING_PTR(text), length);
  copy[length] = '\0';
  return copy;
}

static VALUE project_relative(struct native *native, VALUE path) {
  if (!RB_TYPE_P(path, T_STRING)) return Qnil;

  const char *bytes = RSTRING_PTR(path);
  long length = RSTRING_LEN(path);
  if (length <= native->root_length || memcmp(bytes, native->root, native->root_length) != 0) return Qnil;

  bytes += native->root_length;
  length -= native->root_length;
  for (int index = 0; index < native->ignored_count; index++) {
    long prefix = native->ignored_length[index];
    if (length >= prefix && memcmp(bytes, native->ignored[index], prefix) == 0) return Qnil;
  }

  VALUE relative = rb_utf8_str_new(bytes, length);
  if (rb_enc_str_coderange(relative) == ENC_CODERANGE_BROKEN) return Qnil;
  return rb_str_freeze(relative);
}

static VALUE call_method(VALUE pointer) {
  struct call_arguments *call = (struct call_arguments *)pointer;
  if (call->argument == Qundef) return rb_funcall(call->receiver, call->method, 0);
  return rb_funcall(call->receiver, call->method, 1, call->argument);
}

static VALUE protected_call(VALUE receiver, ID method, VALUE argument) {
  VALUE saved = rb_errinfo();
  struct call_arguments call = {receiver, method, argument};
  int failure = 0;
  VALUE result = rb_protect(call_method, (VALUE)&call, &failure);
  rb_set_errinfo(saved);
  return failure ? Qnil : result;
}

static VALUE enable_for_target(VALUE pointer) {
  struct enable_arguments *enable = (struct enable_arguments *)pointer;
  VALUE options = rb_hash_new();
  rb_hash_aset(options, ID2SYM(id_target), enable->iseq);
  return rb_funcallv_kw(enable->tracepoint, id_enable, 1, &options, RB_PASS_KEYWORDS);
}

static void note_class(struct native *native, VALUE klass) {
  if (st_is_member(native->noted, (st_data_t)klass)) return;
  st_insert(native->noted, (st_data_t)klass, 1);
  protected_call(native->tracer, id_note_class, klass);
}

static void on_call(VALUE tracepoint, void *data) {
  struct native *native = state;
  struct watched *watched = data;
  if (native == NULL) return;

  if (watched->seen_epoch != native->seen_epoch) {
    rb_hash_aset(native->seen, watched->relative, Qtrue);
    watched->seen_epoch = native->seen_epoch;
  }

  rb_trace_arg_t *argument = rb_tracearg_from_tracepoint(tracepoint);
  if (rb_tracearg_event_flag(argument) != RUBY_EVENT_CALL) return;

  if (watched->called_epoch != native->called_epoch) {
    if (rb_hash_lookup2(native->called, watched->relative, Qundef) == Qundef) {
      protected_call(native->tracer, id_note_call, watched->relative);
    }
    watched->called_epoch = native->called_epoch;
  }

  VALUE receiver = rb_tracearg_self(argument);
  if (RB_TYPE_P(receiver, T_CLASS) || RB_TYPE_P(receiver, T_MODULE)) note_class(native, receiver);
}

static void remember(struct native *native, struct watched *watched) {
  if (native->watched_count == native->watched_capacity) {
    native->watched_capacity = native->watched_capacity ? native->watched_capacity * 2 : 256;
    REALLOC_N(native->watched, struct watched *, native->watched_capacity);
  }
  native->watched[native->watched_count++] = watched;
}

static void watch_calls(struct native *native, VALUE iseq, VALUE relative) {
  struct watched *watched = ALLOC(struct watched);
  watched->relative = relative;
  watched->tracepoint = Qnil;
  watched->seen_epoch = 0;
  watched->called_epoch = 0;
  VALUE tracepoint = rb_tracepoint_new(Qnil, CALL_EVENTS, on_call, watched);
  watched->tracepoint = tracepoint;
  remember(native, watched);

  struct enable_arguments enable = {tracepoint, iseq};
  int failure = 0;
  VALUE saved = rb_errinfo();
  rb_protect(enable_for_target, (VALUE)&enable, &failure);
  rb_set_errinfo(saved);
}

static void watch_iseq(struct native *native, VALUE iseq) {
  if (NIL_P(iseq)) return;

  VALUE path = protected_call(iseq, id_absolute_path, Qundef);
  if (NIL_P(path)) path = protected_call(iseq, id_path, Qundef);

  VALUE relative = project_relative(native, path);
  if (NIL_P(relative)) return;

  if (NIL_P(rb_hash_lookup(native->seen, relative))) rb_hash_aset(native->seen, relative, native->loaded);
  rb_hash_aset(native->compiled, relative, Qtrue);
  watch_calls(native, iseq, relative);
}

static void on_compile_or_raise(VALUE tracepoint, void *data) {
  struct native *native = data;
  rb_trace_arg_t *argument = rb_tracearg_from_tracepoint(tracepoint);
  if (rb_tracearg_event_flag(argument) == RUBY_EVENT_SCRIPT_COMPILED) {
    watch_iseq(native, rb_tracearg_instruction_sequence(argument));
    return;
  }

  VALUE exception = rb_tracearg_raised_exception(argument);
  if (!NIL_P(exception)) note_class(native, rb_obj_class(exception));
}

static VALUE native_start(VALUE self, VALUE root, VALUE ignored, VALUE tracer, VALUE seen, VALUE compiled,
                          VALUE called) {
  Check_Type(root, T_STRING);
  Check_Type(ignored, T_ARRAY);
  Check_Type(seen, T_HASH);
  Check_Type(compiled, T_HASH);
  Check_Type(called, T_HASH);
  if (state != NULL && state->started) return Qfalse;

  VALUE object = TypedData_Make_Struct(rb_cObject, struct native, &native_type, state);
  rb_gc_register_mark_object(object);

  state->root = copy_bytes(root);
  state->root_length = RSTRING_LEN(root);
  long count = RARRAY_LEN(ignored);
  if (count > MAX_IGNORED) rb_raise(rb_eArgError, "at most %d ignored prefixes are supported", MAX_IGNORED);
  for (long index = 0; index < count; index++) {
    VALUE prefix = rb_ary_entry(ignored, index);
    Check_Type(prefix, T_STRING);
    state->ignored[state->ignored_count] = copy_bytes(prefix);
    state->ignored_length[state->ignored_count] = RSTRING_LEN(prefix);
    state->ignored_count++;
  }

  state->tracer = tracer;
  state->seen = seen;
  state->compiled = compiled;
  state->called = called;
  state->loaded = ID2SYM(rb_intern("loaded"));
  state->noted = st_init_numtable();
  state->seen_epoch = 1;
  state->called_epoch = 1;
  state->tracepoint = rb_tracepoint_new(Qnil, COMPILE_AND_RAISE_EVENTS, on_compile_or_raise, state);
  rb_tracepoint_enable(state->tracepoint);
  state->started = true;
  return Qtrue;
}

static VALUE native_watch(VALUE self, VALUE iseq) {
  if (state != NULL && state->started) watch_iseq(state, iseq);
  return Qnil;
}

static VALUE native_reset_seen(VALUE self) {
  if (state != NULL) state->seen_epoch++;
  return Qnil;
}

static VALUE native_reset_called(VALUE self) {
  if (state != NULL) state->called_epoch++;
  return Qnil;
}

static VALUE native_reset_noted(VALUE self) {
  if (state != NULL) st_clear(state->noted);
  return Qnil;
}

void Init_specmap_native(void) {
  id_note_call = rb_intern("note_call");
  id_note_class = rb_intern("note_class");
  id_absolute_path = rb_intern("absolute_path");
  id_path = rb_intern("path");
  id_enable = rb_intern("enable");
  id_target = rb_intern("target");

  VALUE module = rb_define_module("SpecmapNative");
  rb_define_singleton_method(module, "start", native_start, 6);
  rb_define_singleton_method(module, "watch", native_watch, 1);
  rb_define_singleton_method(module, "reset_seen", native_reset_seen, 0);
  rb_define_singleton_method(module, "reset_called", native_reset_called, 0);
  rb_define_singleton_method(module, "reset_noted", native_reset_noted, 0);
}
