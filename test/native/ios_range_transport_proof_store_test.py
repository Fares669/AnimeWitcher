"""Exercise extracted, unchanged production Swift TaskStore sidecar methods
against SQLite. The surrounding row schema and transaction adapter are small
test fixtures; no URLSession, actual iOS runtime, or production database
is represented. Real SQL abort triggers model writes that failed despite
the shared upsert helper's ordinary void return.
"""
from pathlib import Path
import os,re,subprocess,tempfile,sys,shutil
from ios_range_plugin_sources import stage_plugin_sources


def production_methods(sources):
    source = (sources / "TaskStore.swift").read_text()
    names = [
        "transitionTask", "compareAndReplaceRangeRow", "sameAWProofRow",
        "observeAWRangeProof", "awRangeProof", "writeAWRangeProof",
        "setAWRangeProof", "revokeAWRangeProof", "fenceRangePause",
        "settleRangePause", "consumeRangeResume",
    ]

    def declaration(name):
        match = re.search(r"^    (?:private )?func " + name + r"\(", source, re.M)
        begin = match.start()
        line = source[begin:source.index("\n", begin)]
        if line.endswith(" }"):
            return line
        end = source.index("\n    }", begin) + len("\n    }")
        return source[begin:end]

    methods = "\n".join(declaration(name) for name in names)
    ddl = (sources / "NativeStore.swift").read_text()
    table = re.search(r"CREATE TABLE IF NOT EXISTS aw_range_resume_proofs.*?;", ddl, re.S).group()
    return methods, table


stub=r'''
import Foundation
import SQLite3
enum State: String {case running,paused}
typealias TaskState = State
struct StoredTaskRow {
    var taskId = "range", group = "animewitcher_parts", taskType = "DownloadTask"
    var parentTaskId: String? = nil
    var state: State = .running, generation: Int64 = 1, taskJson = "immutable"
    var resumeDataJson: String? = nil, canResume: Bool? = nil
    var updatedAtMs: Int64 = 1
}
enum AnimeWitcherRangeResumeFence { static let group = "animewitcher_parts" }
enum DBError: Error {case rejected}
final class NativeStore {
    var db: OpaquePointer?, depth=0
    init() { precondition(sqlite3_open(":memory:", &db)==SQLITE_OK) }
    deinit {sqlite3_close(db)}
    func withDatabase<T>(_ body: (OpaquePointer?)->T)->T {body(db)}
    func exec(_ sql:String)->Bool { sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK }
    func transaction<T>(_ body:()->T)throws->T {
        let d=depth
        let begin=d==0 ? "BEGIN IMMEDIATE;" : "SAVEPOINT sp_\(d);"
        let commit=d==0 ? "COMMIT;" : "RELEASE SAVEPOINT sp_\(d);"
        guard exec(begin) else {throw DBError.rejected}
        depth+=1; defer{depth=d}
        let value=body()
        guard exec(commit) else {
            _=exec(d==0 ? "ROLLBACK;" : "ROLLBACK TO SAVEPOINT sp_\(d);")
            throw DBError.rejected
        }
        return value
    }
}
final class Store {
    let nativeStore=NativeStore()
    func runTransactionOrLog<T>(context:String,defaultValue:T,_ body:()->T)->T {
        do {return try nativeStore.transaction(body)} catch {return defaultValue}
    }
    func bindText(_ stmt:OpaquePointer?,index:Int32,value:String) {
        _=value.withCString{sqlite3_bind_text(stmt,index,$0,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))}
    }
    func getTask(taskId:String)->StoredTaskRow? {nativeStore.withDatabase{db in db.flatMap{getTaskLocked(db:$0,taskId:taskId)}}}
    func getTaskLocked(db:OpaquePointer,taskId:String)->StoredTaskRow? {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT state,generation,task_json,resume_data,can_resume,updated FROM tasks WHERE task_id=?;",-1,&stmt,nil)==SQLITE_OK else{return nil}
        defer{sqlite3_finalize(stmt)}
        bindText(stmt,index:1,value:taskId)
        guard sqlite3_step(stmt)==SQLITE_ROW else{return nil}
        var r=StoredTaskRow()
        r.taskId=taskId
        r.state=State(rawValue:String(cString:sqlite3_column_text(stmt,0)))!
        r.generation=sqlite3_column_int64(stmt,1)
        r.taskJson=String(cString:sqlite3_column_text(stmt,2))
        if let text=sqlite3_column_text(stmt,3){r.resumeDataJson=String(cString:text)}
        if sqlite3_column_type(stmt,4) != SQLITE_NULL { r.canResume = sqlite3_column_int64(stmt,4) != 0 }
        r.updatedAtMs=sqlite3_column_int64(stmt,5)
        return r
    }
    func upsertTaskLocked(db:OpaquePointer,row:StoredTaskRow) {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO tasks VALUES(?,?,?,?,?,?,?);",-1,&stmt,nil)==SQLITE_OK else{return}
        defer{sqlite3_finalize(stmt)}
        bindText(stmt,index:1,value:row.taskId);bindText(stmt,index:2,value:row.state.rawValue)
        sqlite3_bind_int64(stmt,3,row.generation);bindText(stmt,index:4,value:row.taskJson)
        if let v=row.resumeDataJson{bindText(stmt,index:5,value:v)}else{sqlite3_bind_null(stmt,5)}
        if let b=row.canResume{sqlite3_bind_int64(stmt,6,b ? 1:0)}else{sqlite3_bind_null(stmt,6)}
        sqlite3_bind_int64(stmt,7,row.updatedAtMs);_=sqlite3_step(stmt)
    }
    func initTables(){
        precondition(nativeStore.exec("CREATE TABLE tasks(task_id TEXT PRIMARY KEY,state TEXT,generation INTEGER,task_json TEXT,resume_data TEXT,can_resume INTEGER,updated INTEGER);"))
        precondition(nativeStore.exec(TABLE_SQL))
        upsertTaskLocked(db:nativeStore.db!,row:StoredTaskRow())
    }
METHODS
}
var checks=0
func need(_ v:@autoclosure()->Bool,_ reason:String){checks+=1;precondition(v(),reason)}
@main struct Main {
 static func main(){
    let store=Store();store.initTables()
    let initial=store.getTask(taskId:"range")!
    need(store.observeAWRangeProof(for:initial).available,"known empty")
    need(store.setAWRangeProof("fresh",for:initial,replacing:nil),"persist fresh")
    need(store.awRangeProof(for:initial)=="fresh","read owned")
    need(store.nativeStore.exec("CREATE TRIGGER fail_fence BEFORE INSERT ON tasks WHEN NEW.generation=2 BEGIN SELECT RAISE(ABORT,'denied'); END;"),"fault installed")
    need(store.fenceRangePause(initial,now:2)==nil,"failed fence must not cancel")
    need(store.getTask(taskId:"range")?.generation==1,"only old owner")
    _=store.nativeStore.exec("DROP TRIGGER fail_fence;")
    let (fenced,proof)=store.fenceRangePause(initial,now:2)!
    need(fenced.generation==2 && proof=="fresh","captured old proof + new fence")
    need(store.awRangeProof(for:fenced)==nil,"old proof invisible")
    need(!store.setAWRangeProof("late",for:initial,replacing:"fresh"),"old callbacks fenced")
    func settle(_ value:StoredTaskRow)->StoredTaskRow {
        var next=value;next.state = .paused;next.resumeDataJson="opaque";next.canResume=true;return next
    }
    _=store.nativeStore.exec("CREATE TRIGGER fail_settle BEFORE INSERT ON tasks WHEN NEW.state='paused' BEGIN SELECT RAISE(ABORT,'denied'); END;")
    need(store.settleRangePause(taskId:"range",generation:2,group:fenced.group,proof:"paused",transform:settle)==nil,"failed paused write no success")
    need(store.getTask(taskId:"range")?.state == .running,"not falsely paused")
    _=store.nativeStore.exec("DROP TRIGGER fail_settle;")
    let paused=store.settleRangePause(taskId:"range",generation:2,group:fenced.group,proof:"paused",transform:settle)!
    need(store.awRangeProof(for:paused)=="paused" && paused.resumeDataJson=="opaque","paired commit")
    var active=paused;active.state = .running;active.generation=3;active.resumeDataJson=nil;active.canResume=nil
    need(store.nativeStore.exec("CREATE TRIGGER fail_resume BEFORE INSERT ON tasks WHEN NEW.generation=3 BEGIN SELECT RAISE(ABORT,'denied'); END;"),"fault installed")
    need(store.consumeRangeResume(expected:paused,replacement:active,priorProof:"paused",nextProof:"resuming")==nil,"unknown failed write is not definitive no-dispatch")
    need(store.awRangeProof(for:paused)=="paused","failed CAS retained old bytes authority")
    _=store.nativeStore.exec("DROP TRIGGER fail_resume;")
    need(store.consumeRangeResume(expected:paused,replacement:active,priorProof:"paused",nextProof:"resuming")==true,"exact CAS")
    need(store.awRangeProof(for:active)=="resuming","proof+ownership exchange")
    need(store.consumeRangeResume(expected:paused,replacement:active,priorProof:"paused",nextProof:"duplicate")==false,"replay rejected")
    need(store.revokeAWRangeProof("revoked",for:active),"durable negative proof")
    need(!store.setAWRangeProof("forged",for:active,replacing:"resuming"),"same-gen stale observation rejected")
    var rollback=paused;rollback.generation=4
    need(store.consumeRangeResume(expected:active,replacement:rollback,priorProof:"resuming",nextProof:"revived")==true,"rollback owner only")
    need(store.awRangeProof(for:rollback)==nil,"stale sidecar cannot transfer")
    _=store.nativeStore.exec("DROP TABLE aw_range_resume_proofs;")
    need(!store.observeAWRangeProof(for:rollback).available,"unavailable distinct")
    var next=active;next.generation=5
    // A missing optional sidecar must not touch the ordinary durable owner.
    need(store.consumeRangeResume(expected:rollback,replacement:next,priorProof:nil,nextProof:nil)==true,"ordinary exact resume with no proof")
    need(store.getTask(taskId:"range")?.generation==5,"ordinary owner preserved")

    // Repeated native pause/checkpoint/consume cycles in the actual SQLite
    // fixture. A stale callback or a discarded attempt must never steal the
    // current row, and a failed transactional write must not dispatch.
    let stress=Store();stress.initTables()
    var current=stress.getTask(taskId:"range")!
    var currentProof="initial"
    need(stress.setAWRangeProof(currentProof,for:current,replacing:nil),"initial rapid-cycle proof")
    for cycle in 0..<64 {
        let retired=current
        if cycle % 4 == 0 {
            need(stress.nativeStore.exec("CREATE TRIGGER fail_bump BEFORE INSERT ON tasks WHEN NEW.generation=\(retired.generation+1) BEGIN SELECT RAISE(ABORT,'denied'); END;"),"bump fault installed")
            need(stress.fenceRangePause(retired,now:Int64(cycle+10))==nil,"failed rapid pause cannot retire owner")
            need(stress.awRangeProof(for:retired)==currentProof,"failed rapid pause preserves previous proof")
            need(stress.nativeStore.exec("DROP TRIGGER fail_bump;"),"bump fault removed")
        }
        let (fenced,oldProof)=stress.fenceRangePause(retired,now:Int64(cycle+10))!
        need(fenced.generation==retired.generation+1 && oldProof==currentProof,"exact preceding rapid writer")
        let pausedProof="checkpoint-\(cycle)", opaque="opaque-\(cycle)"
        let paused=stress.settleRangePause(taskId:"range",generation:fenced.generation,group:fenced.group,
                                           proof:pausedProof){ row in
            var row=row;row.state = .paused;row.resumeDataJson=opaque;row.canResume=true;return row
        }!
        need(paused.resumeDataJson==opaque && stress.awRangeProof(for:paused)==pausedProof,"exact paused bytes committed")
        need(!stress.revokeAWRangeProof("delayed-old",for:retired),"old completion cannot revoke current checkpoint")
        var successor=paused;successor.generation+=1;successor.state = .running
        successor.resumeDataJson=nil;successor.canResume=nil
        if cycle % 3 == 0 {
            need(stress.nativeStore.exec("CREATE TRIGGER fail_consume BEFORE INSERT ON tasks WHEN NEW.generation=\(successor.generation) BEGIN SELECT RAISE(ABORT,'denied'); END;"),"consume fault installed")
            need(stress.consumeRangeResume(expected:paused,replacement:successor,priorProof:pausedProof,nextProof:"bad") == nil,"failed rapid resume cannot dispatch")
            need(stress.awRangeProof(for:paused)==pausedProof && stress.getTask(taskId:"range")?.resumeDataJson==opaque,"failed rapid resume retains checkpoint")
            need(stress.nativeStore.exec("DROP TRIGGER fail_consume;"),"consume fault removed")
        }
        currentProof="resuming-\(cycle)"
        need(stress.consumeRangeResume(expected:paused,replacement:successor,priorProof:pausedProof,nextProof:currentProof)==true,
             "one exact admitted retry")
        need(stress.consumeRangeResume(expected:paused,replacement:successor,priorProof:pausedProof,nextProof:"duplicate")==false,
             "same checkpoint replay never admits duplicate native writer")
        need(stress.awRangeProof(for:successor)==currentProof && stress.awRangeProof(for:paused)==nil,
             "new generation alone owns the resume proof")
        need(!stress.setAWRangeProof("late-old",for:retired,replacing:oldProof),"delayed retired proof cannot replace current")
        current=successor
    }
    // Explicit deletion after many successful cycles. Existing row checks must
    // prevent any stale status/rollback from recreating the deleted owner.
    need(stress.nativeStore.exec("DELETE FROM tasks WHERE task_id='range';"),"explicit deletion")
    var staleReplacement=current;staleReplacement.generation+=1
    need(stress.consumeRangeResume(expected:current,replacement:staleReplacement,priorProof:currentProof,nextProof:"stale")==false,
         "stale after deletion cannot resurrect task")
    need(stress.getTask(taskId:"range")==nil && !stress.observeAWRangeProof(for:current).available,
         "deleted owner and its proof no longer authoritative")
    print("\(checks) actual SQLite + extracted production Swift sidecar checks passed (64 rapid cycles)")
 }
}
'''
# SQLite system library installed; minimal declarations match these APIs.
header=r'''
typedef struct sqlite3 sqlite3; typedef struct sqlite3_stmt sqlite3_stmt;
typedef void(*sqlite3_destructor_type)(void*);
#define SQLITE_OK 0
#define SQLITE_ROW 100
#define SQLITE_DONE 101
#define SQLITE_NULL 5
int sqlite3_open(const char*,sqlite3**);
int sqlite3_close(sqlite3*);
int sqlite3_exec(sqlite3*,const char*,int(*)(void*,int,char**,char**),void*,char**);
int sqlite3_prepare_v2(sqlite3*,const char*,int,sqlite3_stmt**,const char**);
int sqlite3_finalize(sqlite3_stmt*);
int sqlite3_step(sqlite3_stmt*);
int sqlite3_bind_text(sqlite3_stmt*,int,const char*,int,sqlite3_destructor_type);
int sqlite3_bind_int64(sqlite3_stmt*,int,long long);
int sqlite3_bind_null(sqlite3_stmt*,int);
const unsigned char* sqlite3_column_text(sqlite3_stmt*,int);
long long sqlite3_column_int64(sqlite3_stmt*,int);
int sqlite3_column_int(sqlite3_stmt*,int);
int sqlite3_column_bytes(sqlite3_stmt*,int);
int sqlite3_column_type(sqlite3_stmt*,int);
'''
def quote(sql):return '"'+sql.replace('\n',' ').replace('"','\\"')+'"'
def main():
    compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not compiler:
        raise SystemExit("swiftc is required")
    with tempfile.TemporaryDirectory(prefix="aw-actual-sidecar-sqlite-") as scratch:
        root = Path(scratch)
        methods, table = production_methods(stage_plugin_sources(root))
        flags = []
        if sys.platform != "darwin":
            # The SDK used by Linux CI need not include development headers.
            # Only standard SQLite API signatures required by this test are
            # declared; all database operations use the installed native lib.
            mod = root / "SQLite3"
            mod.mkdir()
            (mod / "db.h").write_text(header)
            (mod / "module.modulemap").write_text('module SQLite3 { header "db.h" link "sqlite3" export * }\n')
            ld = shutil.which("ldconfig") or "/sbin/ldconfig"
            candidates = subprocess.check_output([ld, "-p"], text=True)
            libraries = [line.split("=>", 1)[1].strip() for line in candidates.splitlines()
                         if re.search(r"^\s*libsqlite3\.so\.0\s", line) and "=>" in line]
            if not libraries:
                raise SystemExit("Installed native libsqlite3.so.0 is required")
            (root / "libsqlite3.so").symlink_to(libraries[0])
            flags += ["-I", str(root), "-L", str(root)]
        (root / "Controls.swift").write_text(stub.replace("METHODS", methods).replace("TABLE_SQL", quote(table)))
        subprocess.run([compiler, *flags, "-parse-as-library", str(root / "Controls.swift"), "-o", str(root / "test")],
                       check=True, timeout=90)
        subprocess.run([str(root / "test")], check=True, timeout=30)


if __name__ == "__main__":
    main()
