//
// Switch level simulation of the transistors, the same as trasim_sim.erl
// (after chipsim.js in visual6502), nodes are visited in the same order.
//
#include <string.h>
#include <stdint.h>
#include "erl_nif.h"

#define NONE 0
#define UP   1
#define DOWN 2
#define MAX_ITER 100    // as in chipsim.js
#define MAX_SIZE 65536

typedef struct {
    ErlNifMutex* lock;
    int size;           // largest node id + 1
    int gnd, vcc;
    int largest;        // floating group has the value of the largest node
    int32_t* gate_ix;   // node n is the gate of gate_ix[n]..gate_ix[n+1]-1
    int32_t* gate;      // c1,c2
    int32_t* chan_ix;   // and is connected through the transistors
    int32_t* chan;      // gate,other
    uint8_t* state;     // 0|1
    uint8_t* pull;
    uint64_t* mark;     // last group the node was seen in
    uint64_t* queued;   // last list the node was put in
    uint64_t seq;
    int32_t* group;
    int ngroup;
    int32_t* list;
    int32_t* next;
} sim_t;

static ErlNifResourceType* sim_res;
static ERL_NIF_TERM atom_ok;

static void sim_dtor(ErlNifEnv* env, void* obj)
{
    sim_t* s = obj;
    (void) env;
    enif_free(s->gate_ix); enif_free(s->gate);
    enif_free(s->chan_ix); enif_free(s->chan);
    enif_free(s->state); enif_free(s->pull);
    enif_free(s->mark); enif_free(s->queued);
    enif_free(s->group); enif_free(s->list); enif_free(s->next);
    if (s->lock) enif_mutex_destroy(s->lock);
}

// nodes connected with n, at most size deep
static void add_group(sim_t* s, int n)
{
    int i;
    if (s->mark[n] == s->seq) return;
    s->mark[n] = s->seq;
    s->group[s->ngroup++] = n;
    if (n == s->gnd || n == s->vcc) return;
    for (i = s->chan_ix[n]; i < s->chan_ix[n+1]; i++)
	if (s->state[s->chan[2*i]])
	    add_group(s, s->chan[2*i+1]);
}

static int group_value(sim_t* s)
{
    int i, max = 0, v = 0;

    if (s->mark[s->gnd] == s->seq) return 0;
    if (s->mark[s->vcc] == s->seq) return 1;
    for (i = 0; i < s->ngroup; i++) {
	int n = s->group[i];
	if (s->pull[n] == UP) return 1;
	if (s->pull[n] == DOWN) return 0;
	if (!s->largest && s->state[n]) return 1;
    }
    if (!s->largest) return 0;
    for (i = 0; i < s->ngroup; i++) {
	int n = s->group[i];
	int size = (s->gate_ix[n+1] - s->gate_ix[n]) +
	    (s->chan_ix[n+1] - s->chan_ix[n]);
	if (size > max) { max = size; v = s->state[n]; }
    }
    return v;
}

// calculate the n nodes in s->list, then those changed by that ...
static void recalc(sim_t* s, int n)
{
    int iter, i, j, k;

    for (iter = 0; n > 0 && iter < MAX_ITER; iter++) {
	uint64_t id = ++s->seq;
	int32_t* tmp;
	int nnext = 0;
	for (i = 0; i < n; i++) {
	    int v;
	    if (s->list[i] == s->gnd || s->list[i] == s->vcc) continue;
	    s->seq++;
	    s->ngroup = 0;
	    add_group(s, s->list[i]);
	    v = group_value(s);
	    for (j = 0; j < s->ngroup; j++) {
		int m = s->group[j];
		if (s->state[m] == v || m == s->gnd || m == s->vcc) continue;
		s->state[m] = v;
		for (k = s->gate_ix[m]; k < s->gate_ix[m+1]; k++) {
		    int c1 = s->gate[2*k], c2 = s->gate[2*k+1];
		    if (s->queued[c1] != id) {
			s->queued[c1] = id; s->next[nnext++] = c1;
		    }
		    if (!v && s->queued[c2] != id) {
			s->queued[c2] = id; s->next[nnext++] = c2;
		    }
		}
	    }
	}
	tmp = s->list; s->list = s->next; s->next = tmp;
	n = nnext;
    }
}

static void* copy(ErlNifBinary* b)
{
    void* p = enif_alloc(b->size ? b->size : 1);
    if (p) memcpy(p, b->data, b->size);
    return p;
}

static void* zero(size_t n)
{
    void* p = enif_alloc(n);
    if (p) memset(p, 0, n);
    return p;
}

// ix is size+1 increasing numbers, the last is the number of pairs in dat
static int check_table(ErlNifBinary* ix, ErlNifBinary* dat, int size)
{
    int32_t* a = (int32_t*) ix->data;
    int32_t* d = (int32_t*) dat->data;
    size_t i;
    if (ix->size != (size+1)*sizeof(int32_t) || a[0] != 0) return 0;
    for (i = 0; i < (size_t) size; i++)
	if (a[i+1] < a[i]) return 0;
    if (dat->size != 2*sizeof(int32_t)*(size_t)a[size]) return 0;
    for (i = 0; i < 2*(size_t)a[size]; i++)
	if (d[i] < 0 || d[i] >= size) return 0;
    return 1;
}

// create(Size, Gnd, Vcc, Largest, GateIx, Gate, ChanIx, Chan)
static ERL_NIF_TERM nif_create(ErlNifEnv* env, int argc,
			       const ERL_NIF_TERM argv[])
{
    int size, gnd, vcc, largest;
    ErlNifBinary gi, g, ci, c;
    sim_t* s;
    ERL_NIF_TERM t;
    (void) argc;

    if (!enif_get_int(env, argv[0], &size) || size < 1 || size > MAX_SIZE ||
	!enif_get_int(env, argv[1], &gnd) || gnd < 0 || gnd >= size ||
	!enif_get_int(env, argv[2], &vcc) || vcc < 0 || vcc >= size ||
	!enif_get_int(env, argv[3], &largest) ||
	!enif_inspect_binary(env, argv[4], &gi) ||
	!enif_inspect_binary(env, argv[5], &g) ||
	!enif_inspect_binary(env, argv[6], &ci) ||
	!enif_inspect_binary(env, argv[7], &c) ||
	!check_table(&gi, &g, size) || !check_table(&ci, &c, size))
	return enif_make_badarg(env);
    s = enif_alloc_resource(sim_res, sizeof(sim_t));
    memset(s, 0, sizeof(sim_t));
    s->size = size; s->gnd = gnd; s->vcc = vcc; s->largest = largest;
    s->lock = enif_mutex_create("trasim");
    s->gate_ix = copy(&gi); s->gate = copy(&g);
    s->chan_ix = copy(&ci); s->chan = copy(&c);
    s->state = zero(size); s->pull = zero(size);
    s->mark = zero(size*sizeof(uint64_t));
    s->queued = zero(size*sizeof(uint64_t));
    s->group = zero(size*sizeof(int32_t));
    s->list = zero(size*sizeof(int32_t));
    s->next = zero(size*sizeof(int32_t));
    if (!s->lock || !s->gate_ix || !s->gate || !s->chan_ix || !s->chan ||
	!s->state || !s->pull || !s->mark || !s->queued || !s->group ||
	!s->list || !s->next) {
	enif_release_resource(s);
	return enif_raise_exception(env, enif_make_atom(env, "enomem"));
    }
    t = enif_make_resource(env, s);
    enif_release_resource(s);
    return t;
}

static int get_sim(ErlNifEnv* env, ERL_NIF_TERM t, sim_t** s)
{
    return enif_get_resource(env, t, sim_res, (void**) s);
}

static int get_node(ErlNifEnv* env, ERL_NIF_TERM t, sim_t* s, int* n)
{
    return enif_get_int(env, t, n) && *n >= 0 && *n < s->size;
}

// recalc(Sim, [Node]), set(Sim, [{Node,0|1}])
static ERL_NIF_TERM change(ErlNifEnv* env, const ERL_NIF_TERM argv[], int set)
{
    sim_t* s;
    ERL_NIF_TERM head, tail;
    int n = 0, node, v, arity;
    const ERL_NIF_TERM* elem;

    if (!get_sim(env, argv[0], &s)) return enif_make_badarg(env);
    // check all before anything is changed
    tail = argv[1];
    while (enif_get_list_cell(env, tail, &head, &tail)) {
	if (set) {
	    if (!enif_get_tuple(env, head, &arity, &elem) || arity != 2 ||
		!enif_get_int(env, elem[1], &v)) return enif_make_badarg(env);
	    head = elem[0];
	}
	if (!get_node(env, head, s, &node) || ++n > s->size)
	    return enif_make_badarg(env);
    }
    if (!enif_is_empty_list(env, tail)) return enif_make_badarg(env);
    enif_mutex_lock(s->lock);
    n = 0;
    tail = argv[1];
    while (enif_get_list_cell(env, tail, &head, &tail)) {
	if (set) {
	    enif_get_tuple(env, head, &arity, &elem);
	    enif_get_int(env, elem[1], &v);
	    enif_get_int(env, elem[0], &node);
	    s->pull[node] = (v == 1) ? UP : DOWN;
	}
	else
	    enif_get_int(env, head, &node);
	s->list[n++] = node;
    }
    recalc(s, n);
    enif_mutex_unlock(s->lock);
    return atom_ok;
}

static ERL_NIF_TERM nif_recalc(ErlNifEnv* env, int argc,
			       const ERL_NIF_TERM argv[])
{
    (void) argc;
    return change(env, argv, 0);
}

static ERL_NIF_TERM nif_set(ErlNifEnv* env, int argc,
			    const ERL_NIF_TERM argv[])
{
    (void) argc;
    return change(env, argv, 1);
}

// bits(Sim, [Node]) -> integer(), least significant first, at most 32
static ERL_NIF_TERM nif_bits(ErlNifEnv* env, int argc,
			     const ERL_NIF_TERM argv[])
{
    sim_t* s;
    ERL_NIF_TERM head, tail = argv[1];
    unsigned v = 0;
    int i = 0, node;
    (void) argc;

    if (!get_sim(env, argv[0], &s)) return enif_make_badarg(env);
    while (enif_get_list_cell(env, tail, &head, &tail)) {
	if (i >= 32 || !get_node(env, head, s, &node))
	    return enif_make_badarg(env);
	v |= ((unsigned) s->state[node]) << i++;
    }
    return enif_make_uint(env, v);
}

static ERL_NIF_TERM bytes(ErlNifEnv* env, uint8_t* p, int size)
{
    ERL_NIF_TERM t;
    memcpy(enif_make_new_binary(env, size, &t), p, size);
    return t;
}

// save(Sim) -> {States,Pulls}, a byte for each node
static ERL_NIF_TERM nif_save(ErlNifEnv* env, int argc,
			     const ERL_NIF_TERM argv[])
{
    sim_t* s;
    ERL_NIF_TERM a, b;
    (void) argc;

    if (!get_sim(env, argv[0], &s)) return enif_make_badarg(env);
    enif_mutex_lock(s->lock);
    a = bytes(env, s->state, s->size);
    b = bytes(env, s->pull, s->size);
    enif_mutex_unlock(s->lock);
    return enif_make_tuple2(env, a, b);
}

// restore(Sim, States, Pulls)
static ERL_NIF_TERM nif_restore(ErlNifEnv* env, int argc,
				const ERL_NIF_TERM argv[])
{
    sim_t* s;
    ErlNifBinary a, b;
    (void) argc;

    if (!get_sim(env, argv[0], &s) ||
	!enif_inspect_binary(env, argv[1], &a) || a.size != (size_t) s->size ||
	!enif_inspect_binary(env, argv[2], &b) || b.size != (size_t) s->size)
	return enif_make_badarg(env);
    enif_mutex_lock(s->lock);
    memcpy(s->state, a.data, s->size);
    memcpy(s->pull, b.data, s->size);
    enif_mutex_unlock(s->lock);
    return atom_ok;
}

static ErlNifFunc funcs[] = {
    {"create", 8, nif_create, 0},
    {"recalc", 2, nif_recalc, 0},
    {"set", 2, nif_set, 0},
    {"bits", 2, nif_bits, 0},
    {"save", 1, nif_save, 0},
    {"restore", 3, nif_restore, 0}
};

static int load(ErlNifEnv* env, void** priv, ERL_NIF_TERM info)
{
    (void) priv; (void) info;
    atom_ok = enif_make_atom(env, "ok");
    sim_res = enif_open_resource_type(env, NULL, "trasim", sim_dtor,
				      ERL_NIF_RT_CREATE|ERL_NIF_RT_TAKEOVER,
				      NULL);
    return sim_res ? 0 : -1;
}

static int upgrade(ErlNifEnv* env, void** priv, void** old, ERL_NIF_TERM info)
{
    (void) old;
    return load(env, priv, info);
}

ERL_NIF_INIT(trasim_nif, funcs, load, NULL, upgrade, NULL)
