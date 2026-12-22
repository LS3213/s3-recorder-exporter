-- S3 Recorder Universal V7 beta; V6 sidecar compatibility. Owner-selected local backup only.
-- No network, commands, arbitrary directory access or original writes.
-- Source directory and index format established on S3 eSIM 4.7.0.
local lvgl=require("lvgl")
local SRC="/data/app/recorder/"
local DST="/log/offlinelog/"
local CHUNK=4096
local STEP=524288
local MAX_FILE=4194304 -- beta storage safeguard: 4 MiB per recording
local MAX_INDEX=65536
local MAX_RECORDS=256

local records,idx,started,busy,state={},1,false,false,nil
local function open(p,m)
    if type(io)~="table" or type(io.open)~="function" then return nil,"NO IO" end
    local ok,f,err,n=pcall(io.open,p,m)
    if ok and f then return f end
    return nil,ok and tostring(n or "?") or "EXCEPTION"
end
local function close(f)
    if not f then return true end
    local ok,v=pcall(function() return f:close() end)
    return ok and not not v
end
local function read(f,n)
    local ok,v,err=pcall(function()return f:read(n)end)
    if not ok or err or (v~=nil and type(v)~="string") then return nil,false end
    return v,true
end
local function seek(f,mode,p)
    local ok,v=pcall(function()return f:seek(mode,p or 0)end)
    if ok and type(v)=="number" then return v end
end
local function stat(p)
    local f,e=open(p,"rb")
    if not f then return nil,e end
    local n=seek(f,"end")
    local ok=close(f)
    if not n or not ok then return nil,"STAT" end
    return n
end
local function readtext(p,limit)
    local f,e=open(p,"rb")
    if not f then return nil,e end
    local s,ok=read(f,limit+1)
    local fc=close(f)
    if not ok or not fc or (s and #s>limit) then return nil,"READ/TEXT" end
    return s or ""
end
local function writeNew(p,s)
    -- Never replace a previously existing path.
    local n,e=stat(p)
    if n~=nil or e~="2" then return false,"EXISTS/ACCESS" end
    local f,fe=open(p,"wb")
    if not f then return false,"OPEN "..fe end
    local ok,v=pcall(function()return f:write(s)end)
    local fc=close(f)
    if not ok or not v or not fc then return false,"WRITE" end
    local actual=readtext(p,#s)
    if actual~=s then return false,"VERIFY" end
    return true
end
local function remove(p)
    if type(os)~="table" or type(os.remove)~="function" then return false end
    local ok,v=pcall(os.remove,p)
    if not ok or not v then return false end
    local n,e=stat(p)
    return n==nil and e=="2"
end
local function update(s,a,b)
    for j=1,#s do
        a=a+s:byte(j);b=b+a
        if j%128==0 then a=a%65521;b=b%65521 end
    end
    return a%65521,b%65521
end
local function hash(a,b)return string.format("%04X%04X",b,a)end
local function namehash(s)local a,b=update(s,1,0);return hash(a,b)end
local function hex(s)return (s:gsub(".",function(c)return string.format("%02X",c:byte())end))end
local function u32(s,p)
    if p+3>#s then return nil end
    local a,b,c,d=s:byte(p,p+3)
    return a+b*256+c*65536+d*16777216
end
local function goodname(s)
    return #s>0 and #s<=255 and s~="." and s~=".." and s~="flag.bin"
        and not s:find("/",1,true) and not s:find("\\",1,true)
        and not s:find("[%z\1-\31\127]")
end
local function parse()
    local data,e=readtext(SRC.."flag.bin",MAX_INDEX)
    if not data then return nil,"INDEX "..e end
    local out,seen,p={}, {},1
    while p<=#data do
        if #out>=MAX_RECORDS then return nil,"INDEX LIMIT" end
        local n=u32(data,p)
        if not n or n<1 or n>255 or p+n+8>#data then return nil,"INDEX FORMAT" end
        local name=data:sub(p+4,p+3+n)
        local marker=data:byte(p+n+8)
        if marker~=0 or not goodname(name) or seen[name] then return nil,"INDEX UNSUPPORTED" end
        seen[name]=true
        out[#out+1]={name=name,state="READY"}
        p=p+n+9
    end
    return out
end
local function sourceInfo(r)
    local hits={}
    local unexpected=nil
    for _,suf in ipairs({"",".opus",".ogg"}) do
        local p=SRC..r.name..suf
        local f,e=open(p,"rb")
        if f then
            local h,ok=read(f,64)
            local n=seek(f,"end")
            local fc=close(f)
            if ok and fc and h and #h==64 and h:sub(1,4)=="OggS"
                and h:find("OpusHead",1,true) and n and n>=64 then
                hits[#hits+1]={path=p,size=n,suffix=suf}
            end
        elseif e~="2" then unexpected=e end
    end
    if #hits~=1 then return nil,#hits>1 and "AMBIGUOUS SOURCE" or (unexpected and "SOURCE "..unexpected or "NO OGG OPUS") end
    if unexpected then return nil,"SOURCE ACCESS "..unexpected end
    return hits[1]
end
local function assign(r,s)
    r.path,r.size,r.suffix=s.path,s.size,s.suffix
    -- Stable, ASCII-only ID; exact title hex in info detects collisions.
    r.id=namehash(r.name).."-"..string.format("%d",r.size)
    r.base=DST.."s3rec_u6_"..r.id
    r.info="S3REC_U6\nname_hex="..hex(r.name).."\nsource_bytes="..r.size.."\nsuffix="..r.suffix.."\n"
end
local function source(r)
    local f,e=open(r.path,"rb")
    if not f then return nil,"SRC "..e end
    local h,ok=read(f,64)
    if not ok or not h or #h~=64 or h:sub(1,4)~="OggS" or not h:find("OpusHead",1,true)
        or seek(f,"end")~=r.size or seek(f,"set")~=0 then
        close(f);return nil,"SOURCE CHANGED"
    end
    return f
end
local function sumtext(r,h)
    return "S3REC_U6\nbytes="..r.size.."\nadler32="..h.."\n"
end
local function checkInfo(r)
    local t,e=readtext(r.base..".info",1024)
    if t==r.info then return "MATCH" end
    if t==nil and e=="2" then return "ABSENT" end
    return "OTHER"
end
local function checkSum(r)
    local t,e=readtext(r.base..".sum",128)
    if t==nil and e=="2" then return "ABSENT" end
    if t and t:match("^S3REC_U6\nbytes="..r.size.."\nadler32=%x%x%x%x%x%x%x%x\n$") then return "MATCH",t end
    return "OTHER"
end
local function compare(r,offset,count,a,b)
    local f,e=source(r)
    if not f then return nil,e end
    local g,ge=open(r.base..".opus","rb")
    if not g then close(f);return nil,"DST "..ge end
    local err=nil
    if seek(f,"set",offset)~=offset or seek(g,"set",offset)~=offset then err="SEEK" end
    local left=count
    while not err and left>0 do
        local n=math.min(CHUNK,left)
        local x,xok=read(f,n);local y,yok=read(g,n)
        if not xok or not yok or not x or not y or #x~=n or #y~=n or x~=y then err="BYTE MISMATCH";break end
        a,b=update(x,a,b);left=left-n
    end
    local fc,gc=close(f),close(g)
    if not fc or not gc then err=err or "CLOSE" end
    if err then return nil,err end
    return a,b
end
local function append(r,offset,count)
    local f,e=source(r)
    if not f then return false,e end
    if seek(f,"set",offset)~=offset then close(f);return false,"SRC SEEK" end
    local n,ne=stat(r.base..".opus")
    local mode
    if offset==0 and n==nil and ne=="2" then mode="wb"
    elseif n==offset then mode="ab"
    else close(f);return false,"DST CHANGED" end
    local g,ge=open(r.base..".opus",mode)
    if not g then close(f);return false,"DST OPEN "..ge end
    local left=count;local err
    while left>0 do
        local n=math.min(CHUNK,left)
        local x,ok=read(f,n)
        if not ok or not x or #x~=n then err="SHORT SOURCE";break end
        local wok,v=pcall(function()return g:write(x)end)
        if not wok or not v then err="WRITE ERROR";break end
        left=left-n
    end
    local fc,gc=close(f),close(g)
    if not fc or not gc then err=err or "CLOSE" end
    if err then return false,err end
    if stat(r.base..".opus")~=offset+count then return false,"SIZE MISMATCH" end
    return true
end


-- V7 presentation and controls, one Lua UI instance; no I/O at startup.
local page="home"
local scanerr=nil
local job,timer,confirmKind=nil,nil,nil
local jobSerial=0
local BATCH_LIMIT=8*1024*1024
local refresh
local states={
    ["READY"]="未复制",
    ["EXISTING"]="已有副本，待复核",
    ["PARTIAL"]="部分副本，待继续",
    ["UNAVAILABLE"]="录音无法读取",
    ["TOO LARGE"]="录音过大",
    ["REFUSED"]="已停止操作",
    ["SUM FAILED"]="校验文件写入失败",
    ["COPY VERIFIED"]="复制完成，校验通过",
    ["CLEAN FAILED"]="清理失败",
    ["CLEAN OK"]="副本已清理",
    ["CHECKING COPY"]="正在核对副本",
    ["PREFIX VERIFIED"]="已核对已有数据",
    ["COPY FAILED"]="复制失败",
    ["COPY PAUSED"]="分段复制中",
    ["NO COPY"]="没有临时副本",
    ["INFO FAILED"]="说明文件写入失败",
    ["ERROR"]="发生错误",
    ["PAUSED"]="操作已暂停"
}
local details={
    ["INDEX LIMIT"]="录音数量超出范围",
    ["INDEX FORMAT"]="索引格式不支持",
    ["INDEX UNSUPPORTED"]="索引内容不支持",
    ["INDEX READ/TEXT"]="索引读取失败或过大",
    ["INDEX 2"]="未找到录音索引",
    ["INDEX NO IO"]="文件读取功能不可用",
    ["AMBIGUOUS SOURCE"]="找到多个同名录音",
    ["NO OGG OPUS"]="未找到支持的音频",
    ["Beta limit: 4 MiB"]="测试版单条上限 4 MiB",
    ["SIZE CHANGED"]="录音大小已变化",
    ["CHECKSUM CONFLICT"]="校验文件冲突",
    ["Pull log locally"]="请用 AstroBox 获取日志",
    ["INFO CHANGED"]="说明文件已变化",
    ["SUM REMOVE"]="无法删除校验文件",
    ["AUDIO REMOVE"]="无法删除音频副本",
    ["AUDIO ACCESS"]="无法访问音频副本",
    ["INFO REMOVE"]="无法删除说明文件",
    ["Original unchanged"]="原始录音未修改",
    ["DST CHANGED"]="临时副本已变化",
    ["Tap CONTINUE to copy"]="点击继续复制",
    ["UNEXPECTED SUM"]="校验文件异常",
    ["No cleanup API"]="缺少安全清理功能",
    ["EXPORT CONFLICT"]="发现冲突的导出文件",
    ["UNOWNED FILE"]="发现未知文件，未覆盖",
    ["INCOMPLETE WITH SUM"]="副本不完整",
    ["Stop; check local copies"]="请停止并检查本地副本",
    ["Re-select to continue"]="重新选择后可继续",
    ["EXISTS/ACCESS"]="文件已存在或不可访问",
    ["WRITE"]="写入失败",
    ["WRITE ERROR"]="写入失败",
    ["VERIFY"]="回读校验失败",
    ["SEEK"]="文件定位失败",
    ["SRC SEEK"]="原录音定位失败",
    ["SHORT SOURCE"]="原录音读取不完整",
    ["SOURCE CHANGED"]="原录音已变化",
    ["BYTE MISMATCH"]="数据不一致",
    ["SIZE MISMATCH"]="副本大小不匹配",
    ["CLOSE"]="关闭文件失败",
    ["STAT"]="获取文件大小失败"
}
local function zhDetail(s)
    if not s then return "可复制选中录音" end
    if s:find("[\194-\244]") then return s end
    local base=s:match("^(.-) / CLEAN$")
    if base then return zhDetail(base) end
    if details[s] then return details[s] end
    local done,total=s:match("^(%d+) / (%d+) B$")
    if done then return done.." / "..total.." 字节" end
    local code=s:match("(%d+)$")
    local what
    if s:match("^INDEX ") then what="索引读取失败"
    elseif s:match("^SRC ") or s:match("^SOURCE ") then what="原录音访问失败"
    elseif s:match("^DST ") then what="临时副本访问失败"
    elseif s:match("^OPEN ") then what="无法打开文件"
    else what="请检查文件或设备" end
    return code and (what.."（"..code.."）") or what
end
local function report(s,d,hsh)
    local r=records[idx];if r then r.state=s;r.detail=d;r.hash=hsh end;refresh()
end
local function inspect()
    local r=records[idx];if not r then return end
    if r.path then return true end
    local s,e=sourceInfo(r)
    if not s then report("UNAVAILABLE",e);return end
    assign(r,s)
    if r.size>MAX_FILE then
        report("TOO LARGE","Beta limit: 4 MiB");return true
    end
    local ident,ss=checkInfo(r),checkSum(r)
    local n,ne=stat(r.base..".opus")
    if (n==nil and ne~="2") or ident=="OTHER" or ss=="OTHER" or (n and n>r.size)
      or (ident=="ABSENT" and (n~=nil or ss~="ABSENT"))
      or (ss=="MATCH" and n~=r.size) then
        report("REFUSED","EXPORT CONFLICT")
    elseif ident=="MATCH" then
        if n==r.size and ss=="MATCH" then report("EXISTING","已有副本需重新校验")
        else report("PARTIAL","可安全继续复制") end
    else
        report("READY")
    end
    return true
end
local function scan()
    local r,e=parse()
    started=true;records=r or {};idx=1;state=nil;scanerr=e
    refresh()
end
local function stop(s,d)
    state=nil;report(s,d)
end
local function finishCopy(r)
    if stat(r.base..".opus")~=r.size then stop("REFUSED","SIZE CHANGED");return end
    local hsh=hash(state.a,state.b)
    local ss,txt=checkSum(r)
    if ss=="OTHER" or (ss=="MATCH" and txt~=sumtext(r,hsh)) then stop("REFUSED","CHECKSUM CONFLICT");return end
    if ss=="ABSENT" then
        local ok,e=writeNew(r.base..".sum",sumtext(r,hsh))
        if not ok then stop("SUM FAILED",e.." / CLEAN");return end
    end
    state=nil;report("COPY VERIFIED","Pull log locally",hsh)
end
local function finishClean(r)
    local ss,txt=checkSum(r)
    if ss=="OTHER" or (ss=="MATCH" and (state.target~=r.size or txt~=sumtext(r,hash(state.a,state.b)))) then
        stop("REFUSED","CHECKSUM CONFLICT");return
    end
    if checkInfo(r)~="MATCH" then stop("REFUSED","INFO CHANGED");return end
    if ss=="MATCH" and not remove(r.base..".sum") then stop("CLEAN FAILED","SUM REMOVE");return end
    local n,e=stat(r.base..".opus")
    if n~=nil then
        if n~=state.target or not remove(r.base..".opus") then stop("CLEAN FAILED","AUDIO REMOVE");return end
    elseif e~="2" then stop("CLEAN FAILED","AUDIO ACCESS");return end
    if not remove(r.base..".info") then stop("CLEAN FAILED","INFO REMOVE");return end
    state=nil;report("CLEAN OK","Original unchanged")
end
local function advance(r)
    if not state then return end
    if checkInfo(r)~="MATCH" then stop("REFUSED","INFO CHANGED");return end
    if state.phase=="check" then
        local n,e=stat(r.base..".opus")
        if (n==nil and (e~="2" or state.target~=0)) or (n~=nil and n~=state.target) then stop("REFUSED","DST CHANGED");return end
        local count=math.min(STEP,state.target-state.offset)
        if count>0 then
            local a,b=compare(r,state.offset,count,state.a,state.b)
            if not a then stop("REFUSED",b);return end
            state.a,state.b=a,b;state.offset=state.offset+count
        end
        if state.offset<state.target then report("CHECKING COPY",state.offset.." / "..state.target.." B");return end
        if state.kind=="clean" then finishClean(r);return end
        if state.target==r.size then finishCopy(r);return end
        state.phase="append"
        -- A user tap handles at most one bounded check or copy step, except an empty prefix.
        if count>0 then report("PREFIX VERIFIED","Tap CONTINUE to copy");return end
    end
    local count=math.min(STEP,r.size-state.offset)
    if count<=0 then finishCopy(r);return end
    if checkSum(r)~="ABSENT" then stop("REFUSED","UNEXPECTED SUM");return end
    local ok,e=append(r,state.offset,count)
    if not ok then stop("COPY FAILED",e.." / CLEAN");return end
    local a,b=compare(r,state.offset,count,state.a,state.b)
    if not a then stop("COPY FAILED",b.." / CLEAN");return end
    state.a,state.b=a,b;state.offset=state.offset+count
    if state.offset==r.size then finishCopy(r)
    else report("COPY PAUSED",state.offset.." / "..r.size.." B") end
end
local function begin(kind)
    if not started or #records==0 then return end
    if not inspect() then return end
    local r=records[idx]
    if r.size>MAX_FILE then stop("TOO LARGE","Beta limit: 4 MiB");return end
    if type(os)~="table" or type(os.remove)~="function" then stop("REFUSED","No cleanup API");return end
    if state and state.kind==kind then advance(r);return end
    state=nil
    local ident=checkInfo(r)
    local n,e=stat(r.base..".opus")
    local ss=checkSum(r)
    if n==nil and e~="2" then stop("REFUSED","DST ACCESS "..e);return end
    if ident=="OTHER" or ss=="OTHER" or (n and n>r.size) then stop("REFUSED","EXPORT CONFLICT");return end
    if ident=="ABSENT" then
        if n~=nil or ss~="ABSENT" then stop("REFUSED","UNOWNED FILE");return end
        if kind=="clean" then stop("NO COPY","Original unchanged");return end
        local ok,we=writeNew(r.base..".info",r.info)
        if not ok then stop("INFO FAILED",we);return end
    end
    if ss=="MATCH" and n~=r.size then stop("REFUSED","INCOMPLETE WITH SUM");return end
    state={kind=kind,phase="check",target=n or 0,offset=0,a=1,b=0}
    advance(r)
end

-- Bounded work: one 512 KiB step per callback. Never loop over whole audio in a UI event.
local function dispatch(kind)
    if busy then return end
    busy=true
    local ok=pcall(begin,kind)
    if not ok then state=nil;report("ERROR","Stop; check local copies") end
    busy=false
end
local function stopTimer()
    local t=timer;timer=nil
    if t then
        pcall(function()t:pause()end)
        pcall(function()t:delete()end)
    end
end
local function leavePage(to)
    if busy then return end
    stopTimer()
    job=nil;state=nil;confirmKind=nil;page=to
    refresh()
end
local function goRecord()
    if busy or #records==0 then return end
    page="record";state=nil;inspect();refresh()
end
local function nav(delta)
    if busy or page~="record" or #records==0 then return end
    state=nil
    idx=math.min(#records,math.max(1,idx+delta))
    inspect();refresh()
end
local function rescan()
    if busy then return end
    stopTimer();job=nil;state=nil;page="home";busy=true
    local ok=pcall(scan)
    busy=false
    if not ok then records={};started=true;scanerr="INDEX FORMAT" end
    refresh()
end
local function confirm(kind)
    if busy or #records==0 then return end
    confirmKind=kind;page="confirm";state=nil;refresh()
end
local function finishBatch(reason)
    if not job then return end
    job.running=false;job.reason=reason
    state=nil;stopTimer();refresh()
end
local function batchStep()
    if not job or not job.running or busy or page~="batch" then return end
    if job.i>#records then finishBatch("完成");return end
    idx=job.i
    local r=records[idx]
    if not job.prepared then
        local ok=inspect()
        if not ok or not r.size or r.size>MAX_FILE then
            job.skipped=job.skipped+1
            job.i=job.i+1
            if job.i>#records then finishBatch("完成") else refresh() end
            return
        end
        if job.kind=="copy" then
            local n,ne=stat(r.base..".opus")
            -- Unowned/conflicting files are still refused by begin(), not treated as available space.
            local needed=(n and n<=r.size) and (r.size-n) or r.size
            if job.used+needed>BATCH_LIMIT then finishBatch("本批容量已达上限");return end
            job.used=job.used+needed
        end
        job.prepared=true
    end
    dispatch(job.kind)
    if state then refresh();return end
    if r.state=="COPY VERIFIED" or r.state=="CLEAN OK" then
        job.ok=job.ok+1
    elseif r.state=="NO COPY" then
        job.skipped=job.skipped+1
    else
        job.failed=job.failed+1
        finishBatch("遇到问题，已停止");return
    end
    job.i=job.i+1;job.prepared=false
    if job.i>#records then finishBatch("完成") else refresh() end
end
local function doStep()
    local ok=pcall(batchStep)
    if not ok then busy=false;finishBatch("处理异常，已停止") end
end
local function startBatch()
    if busy or page~="confirm" or not confirmKind then return end
    local kind=confirmKind
    confirmKind=nil;state=nil;page="batch";jobSerial=jobSerial+1
    job={kind=kind,i=1,ok=0,skipped=0,failed=0,used=0,prepared=false,running=true,serial=jobSerial}
    refresh()
    doStep()
    if not job or not job.running then return end
    -- Community Lua/LVGL timer API; guarded because firmware variants may omit it.
    -- Continue button always works, including if the timer exists but never fires.
    if type(lvgl.Timer)=="function" then
        local serial=job.serial
        local ok,t=pcall(lvgl.Timer,{period=180,cb=function()
            if not job or job.serial~=serial or not job.running or page~="batch" then return end
            local visible=true
            local vOK,v=pcall(function()return scr:is_visible()end)
            if vOK and v==false then visible=false end
            if not visible then finishBatch("已离开页面，操作暂停");return end
            doStep()
        end})
        if ok and t and job and job.running then timer=t end
    end
    refresh()
end

-- Original round-screen design implemented using the confirmed Lua object/label API.
local w,h=lvgl.HOR_RES(),lvgl.VER_RES()
scr=lvgl.Object(nil,{w=w,h=h,bg_color=0x080D13,bg_opa=lvgl.OPA(100),border_width=0,pad_all=0})
scr:clear_flag(lvgl.FLAG.SCROLLABLE)
local function sx(n)return math.floor(n*w/466)end
local function sy(n)return math.floor(n*h/466)end
local C={bg=0x080D13,card=0x14212D,track=0x30404E,button=0x243544,
    text=0xF0F6FC,muted=0x9DB0BF,accent=0x63E6BE,ink=0x052E26,
    yellow=0xF8CE78,warn=0x533C26,red=0xFFAA9C}
local fonts={}
local function font(size)
    if not fonts[size] then
        local ok,f=pcall(lvgl.Font,"MiSans-Regular",size)
        if ok then fonts[size]=f end
    end
    return fonts[size]
end
local function rect(parent,x,y,ww,hh,color,radius)
    local o=lvgl.Object(parent,{x=sx(x),y=sy(y),w=sx(ww),h=sy(hh),bg_color=color,
        bg_opa=lvgl.OPA(100),border_width=0,pad_all=0,radius=radius or 0})
    o:clear_flag(lvgl.FLAG.SCROLLABLE);o:clear_flag(lvgl.FLAG.CLICKABLE)
    return o
end
local function label(parent,x,y,ww,text,size,color)
    local p={x=sx(x),y=sy(y),w=sx(ww),text=text,text_color=color,text_align=2}
    p.text_font=font(size)
    local ok,o=pcall(lvgl.Label,parent,p)
    if not ok then p.text_font=nil;o=lvgl.Label(parent,p) end
    o:clear_flag(lvgl.FLAG.CLICKABLE)
    return o
end
local function set(l,text,color)
    local p={text=text or ""}
    if color then p.text_color=color end
    l:set(p)
end
local function visible(o,on)
    if on then o:clear_flag(lvgl.FLAG.HIDDEN) else o:add_flag(lvgl.FLAG.HIDDEN) end
end
local function clip(s,limit)
    local out,used={},0
    for c in s:gmatch("[\1-\127\194-\244][\128-\191]*") do
        local cost=#c==1 and 0.57 or 1
        if used+cost>limit then return table.concat(out).."…" end
        out[#out+1]=c;used=used+cost
    end
    return table.concat(out)
end
local function nameParts(s)
    local a,b=s:match("^(.-) (.*)$")
    if a and #a>0 and #b>0 then return clip(a,13),clip(b,13) end
    local first,second={},{}
    local used=0;local rest=false
    for c in s:gmatch("[\1-\127\194-\244][\128-\191]*") do
        local cost=#c==1 and 0.57 or 1
        if not rest and used+cost>13 then used=0;rest=true end
        if rest then
            if used+cost>13 then second[#second+1]="…";break end
            second[#second+1]=c
        else first[#first+1]=c end
        used=used+cost
    end
    return table.concat(first),table.concat(second)
end
local function sizeText(n)
    if not n then return "文件大小未知" end
    if n>=1048576 then return string.format("%.2f MiB",n/1048576) end
    return string.format("%.1f KiB",n/1024)
end
local header=label(scr,80,43,306,"",29,C.text)
local sub=label(scr,76,81,314,"",18,C.muted)
local card=rect(scr,58,111,350,157,C.card,23)
local line1=label(card,14,12,322,"",23,C.text)
local line2=label(card,14,42,322,"",23,C.text)
local line3=label(card,15,76,320,"",18,C.muted)
local line4=label(card,15,105,320,"",20,C.accent)
local line5=label(card,15,132,320,"",15,C.muted)
local countBig=label(card,25,19,300,"",48,C.accent)
local barTrack=rect(scr,91,272,284,6,C.track,3)
local barFill=rect(scr,91,272,1,6,C.accent,3)
local function progress(frac)
    if not frac then visible(barTrack,false);visible(barFill,false);return end
    visible(barTrack,true);visible(barFill,frac>0)
    barFill:set{w=math.max(1,sx(284*math.max(0,math.min(1,frac))))}
end
local buttons={}
local function button(key,x,y,ww,hh,color,txtColor)
    local b=rect(scr,x,y,ww,hh,color,16)
    local l=label(b,3,math.floor((hh-23)/2),ww-6,"",21,txtColor)
    local item={b=b,l=l,action=nil,color=color,txtColor=txtColor}
    buttons[key]=item
    b:onevent(lvgl.EVENT.CLICKED,function()
        if item.action and not busy then item.action() end
    end)
    return item
end
button("main",76,289,314,48,C.accent,C.ink)
button("left",79,289,152,48,C.button,C.text)
button("right",235,289,152,48,C.button,C.text)
button("left2",88,344,142,45,C.button,C.text)
button("right2",236,344,142,45,C.button,C.text)
button("back",153,395,160,36,C.button,C.text)
local function action(key,txt,fn,color,fg)
    local item=buttons[key];item.action=fn
    if not fn then visible(item.b,false);item.b:clear_flag(lvgl.FLAG.CLICKABLE);return end
    item.b:set{bg_color=color or item.color}
    set(item.l,txt,fg or item.txtColor);visible(item.b,true);item.b:add_flag(lvgl.FLAG.CLICKABLE)
end
local function resetButtons()
    for key in pairs(buttons) do action(key,nil,nil) end
end
local function setCard(a,b,c,d,e,dc)
    visible(countBig,false)
    for _,l in ipairs({line1,line2,line3,line4,line5}) do visible(l,true) end
    set(line1,a,C.text);set(line2,b,C.text);set(line3,c,C.muted);set(line4,d,dc or C.accent);set(line5,e,C.muted)
end
local function totalVerified()
    local n=0
    for _,r in ipairs(records) do if r.state=="COPY VERIFIED" then n=n+1 end end
    return n
end
local function single(kind)
    if page~="record" then return end
    if kind=="clean" and (not state or state.kind~="clean") then
        confirmKind="singleClean";page="confirm";state=nil;refresh();return
    end
    dispatch(kind);refresh()
end
local function statusColor(stateName)
    if stateName=="COPY VERIFIED" or stateName=="CLEAN OK" then return C.accent end
    if stateName=="READY" or stateName=="NO COPY" then return C.muted end
    if stateName=="COPY FAILED" or stateName=="CLEAN FAILED" or stateName=="REFUSED" or stateName=="ERROR" then return C.red end
    return C.yellow
end
refresh=function()
    resetButtons();progress(nil)
    if page=="home" then
        set(header,"录音导出",C.text);set(sub,"本地备份 · 不修改原录音",C.muted)
        if started and not scanerr then
            setCard("","","手表录音总数","本次已校验 "..totalVerified().." 条",#records==0 and "录音列表为空" or "选择录音或批量操作")
            visible(line1,false);visible(line2,false);visible(countBig,true);set(countBig,tostring(#records),C.accent)
            if #records>0 then
                action("main","浏览录音",goRecord)
                action("left2","重新扫描",rescan)
                action("right2","批量操作",function()leavePage("menu")end)
            else action("main","重新扫描",rescan) end
        else
            setCard(scanerr and "扫描未成功" or "备份你的录音",scanerr and clip(zhDetail(scanerr),13) or "请先断开互联网",
                "保留蓝牙连接","仅在本地处理","阅读说明后操作",C.yellow)
            action("main",started and "重新扫描" or "开始扫描",rescan)
        end
    elseif page=="record" then
        local r=records[idx]
        set(header,"录音详情");set(sub,"第 "..idx.." / "..#records.." 条")
        local a,b=nameParts(r.name)
        local d=states[r.state] or "待检查"
        local e=clip(zhDetail(r.detail),20)
        setCard(a,b,sizeText(r.size),clip(d,15),e,statusColor(r.state))
        if state then progress(state.target and state.kind=="clean" and state.target>0 and state.offset/state.target or r.size and state.offset/r.size or 0)
        elseif r.state=="COPY VERIFIED" then progress(1) end
        action("left",state and state.kind=="copy" and "继续复制" or "复制录音",function()single("copy")end,C.accent,C.ink)
        action("right",state and state.kind=="clean" and "继续清理" or "清理副本",function()single("clean")end,C.warn,C.yellow)
        if idx>1 then action("left2","上一条",function()nav(-1)end) end
        if idx<#records then action("right2","下一条",function()nav(1)end) end
        action("back","返回首页",function()leavePage("home")end)
    elseif page=="menu" then
        set(header,"批量操作");set(sub,"共 "..#records.." 条录音")
        setCard("批量备份","一批完成多条录音","原始文件始终只读","复制后用 AstroBox 获取日志","请先断网，保留蓝牙")
        action("main","一键复制全部",function()confirm("copy")end)
        action("left2","批量清理",function()confirm("clean")end,C.warn,C.yellow)
        action("right2","返回首页",function()leavePage("home")end)
    elseif page=="confirm" then
        local clean=confirmKind~="copy"
        set(header,clean and "确认清理" or "确认复制")
        set(sub,clean and "请先核对已保存的录音" or "确认手机与手表已离线")
        if clean then
            setCard("已完成电脑备份？","仅删除临时副本","不删除手表原始录音","清理前仍会逐段核验","未备份请返回",C.yellow)
        else
            setCard("保持蓝牙连接","不要上传设备日志","单条最大 4 MiB","每批新复制最多 8 MiB","长录音自动分段处理",C.yellow)
        end
        action("main",clean and "已备份，确认清理" or "已断网，开始复制",function()
            if confirmKind=="singleClean" then confirmKind=nil;page="record";dispatch("clean");refresh()
            else startBatch() end
        end,clean and C.warn or C.accent,clean and C.yellow or C.ink)
        action("back","返回",function()leavePage(confirmKind=="singleClean" and "record" or "menu")end)
    elseif page=="batch" and job then
        local r=records[math.min(job.i,#records)]
        set(header,job.kind=="copy" and "批量复制" or "批量清理")
        set(sub,"已处理 "..(job.ok+job.skipped+job.failed).." / "..#records.." 条")
        if job.running then
            local a,b=nameParts(r.name)
            setCard(a,b,"第 "..job.i.." 条 · "..sizeText(r.size),job.prepared and (states[r.state] or "准备处理") or "准备处理",job.prepared and clip(zhDetail(r.detail),20) or "即将核对录音",job.prepared and statusColor(r.state) or C.muted)
            local fraction=state and r.size and math.min(1,state.offset/r.size) or 0
            progress((job.i-1+fraction)/math.max(1,#records))
            action("main","继续处理",doStep)
            action("back","暂停返回",function()leavePage("home")end)
        else
            setCard(job.reason or "任务结束","成功 "..job.ok.." 条",
                "跳过 "..job.skipped.." 条  ·  失败 "..job.failed.." 条",
                job.kind=="copy" and "请本地获取日志" or "原始录音未修改",
                job.reason=="完成" and "请核对本次处理数量" or "检查录音详情后再操作",job.failed>0 and C.yellow or C.accent)
            progress((job.ok+job.skipped+job.failed)/math.max(1,#records))
            action("main","返回首页",function()leavePage("home")end)
            action("back","录音详情",function()stopTimer();job=nil;state=nil;goRecord()end)
        end
    end
end
-- Stop scheduled work when the Lua screen is actually unloaded/deleted, if exposed.
local function lifecycleStop()
    if job and job.running then job.running=false;job.reason="操作已暂停";state=nil end
    stopTimer()
end
if lvgl.EVENT.SCREEN_UNLOADED then pcall(function()scr:onevent(lvgl.EVENT.SCREEN_UNLOADED,function()lifecycleStop();pcall(refresh)end)end) end
if lvgl.EVENT.DELETE then pcall(function()scr:onevent(lvgl.EVENT.DELETE,lifecycleStop)end) end
refresh()
