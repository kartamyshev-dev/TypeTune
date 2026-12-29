"""How many phrases came out right, usable or spoiled. python3 scripts/score-phrases.py SET.jsonl OUT.jsonl... ; -v shows the wrong ones"""
import json,re,sys,collections
def rd(p): return [json.loads(l) for l in open(p,encoding="utf-8")]
yo=lambda s:s.replace("ё","е").replace("Ё","Е").replace("–","—").replace("…","...").replace("“","«").replace("”","»").strip()
words=lambda s:re.findall(r"[a-zа-я0-9]+",yo(s).lower())
def judge(item,out):
    ok={yo(x) for x in [item["clean"]]+item.get("accept",[])}; o=yo(out)
    if o in ok: return "right"
    g=words(item["clean"]); t=words(item["typed"]); w=words(out)
    if w!=g:
        # spoiled: a word that was typed right is now another one, or words appeared or vanished
        good=collections.Counter(t)&collections.Counter(g); lost=good-collections.Counter(w)
        return "spoiled" if lost or len(w)<len(g)-1 or len(w)>len(g)+1 else "typo-left"
    strip=lambda s:re.sub(r"[.!?]+$","",s)
    if any(strip(o)==strip(x) for x in ok): return "end-mark"
    if any(o.lower()==x.lower() for x in ok): return "capital"
    best=min(ok,key=lambda x:abs(x.count(",")-o.count(",")))
    return "comma-extra" if o.count(",")>max(x.count(",") for x in ok) else "comma-missed" if o.count(",")<min(x.count(",") for x in ok) else "marks"
if __name__=="__main__":
    v="-v" in sys.argv; a=[x for x in sys.argv[1:] if x!="-v"]; S={r["id"]:r for r in rd(a[0])}
    for p in a[1:]:
        C=collections.Counter(); K=collections.defaultdict(collections.Counter); T=[]
        for r in rd(p):
            it=S[r["id"]]; j=judge(it,r["out"]); C[j]+=1; K[it["kind"]][j]+=1; T.append(r.get("s",0))
            if v and j!="right": print(f"  [{j}] {it['typed']}\n      -> {r['out']}\n      == {it['clean']}")
        n=sum(C.values()); T.sort()
        print(f"{p}: right {C['right']}/{n} = {100*C['right']/n:.0f}%  spoiled {C['spoiled']} = {100*C['spoiled']/n:.1f}% ", dict(C), "| by kind", {k:f"{c['right']}/{sum(c.values())}" for k,c in K.items()}, "| s p50",T[n//2])
