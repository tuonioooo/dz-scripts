#!/bin/sh
""":"
if [ ! -x /usr/bin/python3 ]; then
    echo '需要 /usr/bin/python3 (>= 3.9)，请先安装 python3。' >&2
    exit 1
fi
exec /usr/bin/python3 -I -X utf8 "$0" "$@"
":"""
"""dz sing-box client | local-first | standalone, no third-party Python packages"""
import base64, contextlib, copy, fcntl, getpass, hashlib, ipaddress, json, os, re, secrets, shutil, socket, stat, subprocess, sys, tempfile, time, unicodedata, uuid
from pathlib import Path
from urllib.parse import urlsplit
A=Path('/opt/dz-sb-client')
UNIT=Path('/etc/systemd/system/dz-sb-client.service')
UID=0
MARK="dz-sb-client format 1\n"
GEN=r'g-[0-9a-f]{16}'
VERSION='2.0.0'
MANAGER='/opt/dz-sb-client/manager'
HISTORY_LIMIT=5
class Cancel(Exception): pass
class Leave(Exception): pass
def req(b,msg):
    if not b: raise ValueError(msg)
def trusted(p,kind='file'):
    st=p.lstat()
    req(st.st_uid==UID and not st.st_mode&0o022 and (stat.S_ISREG(st.st_mode) if kind=='file' else stat.S_ISDIR(st.st_mode)), '文件归属、权限或类型异常，拒绝操作。')
def safeget(p):
    trusted(p)
    return p.read_text()
def syncdir(p):
    fd=os.open(p,os.O_RDONLY|os.O_DIRECTORY)
    try:os.fsync(fd)
    finally:os.close(fd)
def put(p,v,mode=0o600):
    fd,path=tempfile.mkstemp(prefix='.write-',dir=p.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            os.fchmod(f.fileno(),mode);f.write(v.encode() if isinstance(v,str) else v);f.flush();os.fsync(f.fileno())
        os.replace(path,p);syncdir(p.parent)
    finally:
        Path(path).unlink(missing_ok=True)
def js(v):return json.dumps(v,ensure_ascii=False,indent=2)+'\n'
def run(*args,check=True,timeout=18):
    try:r=subprocess.run([str(x) for x in args],capture_output=True,text=True,errors='replace',timeout=timeout)
    except (OSError,subprocess.TimeoutExpired):raise ValueError('系统工具不可用或超时，请检查依赖与服务状态。') from None
    if check and r.returncode:
        tool=Path(str(args[0])).name
        if len(args)>1 and args[1]=='check':
            raise ValueError('核心未通过配置校验，请检查协议、传输参数及核心版本。')
        hint={'systemctl':'请检查服务状态和 systemd 权限。','ip':'请检查 iproute2 与路由。','ss':'请检查 iproute2 和端口权限。','systemd-run':'无法设置自动回退，请检查 systemd 定时器。'}
        raise ValueError(f'{tool} 执行失败（退出码 {r.returncode}）。'+hint.get(tool,'请检查依赖和权限。'))
    return r
def ctl(*args,**k):return run('systemctl',*args,**k)
def unit():
    return '[Unit]\nDescription=DZ managed sing-box client\nAfter=network-online.target\nWants=network-online.target\n[Service]\nType=simple\nExecStart=/opt/dz-sb-client/manager --serve\nUser=root\nUMask=0077\nNoNewPrivileges=yes\nCapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW\nProtectSystem=strict\nProtectHome=yes\nPrivateTmp=yes\nProtectKernelTunables=yes\nProtectControlGroups=yes\nStandardOutput=null\nStandardError=null\nRestart=no\n[Install]\nWantedBy=multi-user.target\n'
def owned():
    trusted(A,'dir');req(A.stat().st_mode&0o077==0 and safeget(A/'owner')==MARK and safeget(UNIT)==unit(),'未安装、服务已被修改或非本工具所有。')
def validgen(g):req(re.fullmatch(GEN,g),'无效配置版本。');return g
def current():return validgen(safeget(A/'current').strip())
def select(g):put(A/'current',validgen(g))
def readstate(g=None):
    p=A/(g or current());trusted(p,'dir');return json.loads(safeget(p/'state'))
def empty():return dict(nodes={},selected=None,port=10808,mode='local')
def label(s):
    req(isinstance(s,str) and re.fullmatch(r'[\w-]{1,20}',s),'节点别名限 1–20 个字母、汉字、数字、下划线或短横线。');return s
def port(s):
    req(re.fullmatch(r'[0-9]{1,5}',str(s)) and 1024<=int(s)<=65535,'Mixed 端口范围是 1024–65535。');return int(s)
def cidrs(s):
    a=s.split(',');req(0<len(a)<=16,'请输入 1–16 个 CIDR。')
    try:v=[ipaddress.ip_network(x.strip(),strict=True) for x in a]
    except ValueError:raise ValueError('CIDR 无效或没有按网段对齐。') from None
    req(all('/' in x and n.prefixlen>= (8 if n.version==4 else 16) for x,n in zip(a,v)),'分流请使用明确的 CIDR，不能覆盖默认路由。');return [str(n) for n in v]
def localize(s):
    t={k:copy.deepcopy(s[k]) for k in ('nodes','selected','port')};t['mode']='local';return t
def render(s):
    ib=[dict(type='mixed',tag='local',listen='127.0.0.1',listen_port=port(s['port']))];route={}
    out=copy.deepcopy(s['nodes'][s['selected']]) if s['selected'] else None
    if s['mode']!='local':
        req(out is not None,'TUN 需要已选节点。');old=out['server']
        if out.get('tls',{}).get('enabled') and not out['tls'].get('server_name'):out['tls']['server_name']=old
        if out.get('transport',{}).get('type')=='ws' and 'Host' not in out['transport'].get('headers',{}):out['transport'].setdefault('headers',{})['Host']=old
        out['server']=s['lit']
        tun=dict(type='tun',tag='captured',interface_name='dzsb0',address=['198.18.75.1/30','fd57:7a9e:1133::1/126'],auto_route=True,auto_redirect=False,dns_mode='disabled',strict_route=False,route_exclude_address=s['exclude'],iproute2_table_index=21322,iproute2_rule_index=18220)
        if s['mode']=='split':tun['route_address']=s['include']
        ib.append(tun);route['auto_detect_interface']=True
    if out:route['final']='proxy'
    else:route['rules']=[{'action':'reject'}]
    conf=dict(log={'disabled':True},inbounds=ib,outbounds=[out] if out else [],route=route)
    if out and not is_ip(out['server']):
        conf['dns']={'servers':[{'type':'local','tag':'host-dns'}]}
        route['default_domain_resolver']='host-dns'
    return conf
def is_ip(x):
    try:ipaddress.ip_address(x);return True
    except ValueError:return False
def checkcfg(p,bin=None):run(bin or A/'core','check','-c',p)
def stage(s,bin=None):
    g='g-'+secrets.token_hex(8);p=A/g;p.mkdir(mode=0o700)
    try:
        put(p/'state',js(s));put(p/'config.json',js(render(s)));checkcfg(p/'config.json',bin)
        put(p/'seal',hashlib.sha256((p/'state').read_bytes()+(p/'config.json').read_bytes()).hexdigest())
    except BaseException:
        for q in ('seal','state','config.json'):(p/q).unlink(missing_ok=True)
        p.rmdir();raise
    return g
def active():return ctl('is-active','--quiet',UNIT.name,check=False).returncode==0
def running_owned():
    if not active():return 0
    return int(ctl('show','-p','MainPID','--value',UNIT.name).stdout.strip())
def conflicts():
    result=run('pgrep','-x','sing-box',check=False)
    req(result.returncode in (0,1),'无法可靠检测其他 sing-box 实例。')
    own=running_owned()
    req(all(int(p)==own for p in result.stdout.split()),'检测到其他 sing-box 实例，拒绝接管。')
    entries=ctl('list-units','--type=service','--state=active,activating','--no-legend','--plain').stdout.lower().splitlines()
    req(not any(re.search(r'\b(?:sing-box|singbox|xray|v2ray|mihomo|clash|tailscale|zerotier|warp-svc|wg-quick|openvpn)',x.split()[0]) for x in entries if x.split() and x.split()[0]!=UNIT.name),'存在其他代理/VPN 服务，拒绝自动共存。')
def socket_free(p):
    with socket.socket() as so:
        try:so.bind(('127.0.0.1',p))
        except OSError:raise ValueError(f'127.0.0.1:{p} 无法绑定，请检查占用或修改本地端口。') from None
def restart_verify(action='restart'):
    ctl(action,UNIT.name);p=readstate()['port']
    for _ in range(20):
        if active():
            try:
                with socket.create_connection(('127.0.0.1',p),timeout=.3):pass
                pid=running_owned()
                listeners=run('ss','-Hlnpt',f'sport = :{p}').stdout
                if pid and f'pid={pid},' in listeners and Path(f'/proc/{pid}/exe').samefile(A/'core'):return
            except OSError:pass
        time.sleep(.2)
    raise ValueError('服务未就绪：检查本地端口、服务状态或 TUN 权限。')
def apply(s):
    owned()
    old=current()
    genfiles(A/old)
    before=readstate(old)
    if before==s:
        return old
    changed=render(effective(before))!=render(s)
    was=changed and active()
    if was:
        conflicts()
        if before['port']!=s['port']:
            socket_free(s['port'])
    new=stage(s)
    switched=False
    try:
        select(new)
        switched=True
        if was:restart_verify()
    except BaseException as exc:
        try:
            select(old)
            if was and switched:restart_verify()
        except Exception:
            raise ValueError('应用失败，旧服务未能恢复。请检查端口与服务日志。') from None
        if isinstance(exc,KeyboardInterrupt):raise
        detail=str(exc) if type(exc) is ValueError else ''
        raise ValueError('应用失败，已恢复之前的配置。'+detail) from None
    prune_history()
    return new

def boot():return Path('/proc/sys/kernel/random/boot_id').read_text().strip()
def effective(s):return s if s['mode']=='local' or s.get('boot')==boot() else localize(s)
def fixed_network(s):return s['mode']=='local' or s.get('boot')!=boot()
def local_required(s):req(fixed_network(s),'请先切回本地模式，再改节点/端口、重启或升级。')
def pending():return json.loads(safeget(A/'pending')) if (A/'pending').exists() else None
def no_pending():req(not pending(),'TUN 试用中，请从新 SSH 连接确认或执行 --local。')

def reconcile():
    # Called under lock. A previous boot's service already uses the local fallback.
    r=pending()
    if r and r['boot']!=boot():
        old=validgen(r['old'])
        genfiles(A/old)
        req(readstate(old)['mode']=='local','回退版本异常，请检查配置。')
        select(old)
        (A/'confirmed').unlink(missing_ok=True)
        (A/'pending').unlink()
        note('warn','主机已重启，已恢复本地配置并清除上次试用记录。')
    elif r and time.monotonic()>=r['deadline']:
        rollback(r['id'])
        note('warn','TUN 确认已超时，已回退。')
    elif not r:
        s=readstate()
        if s['mode']!='local' and s.get('boot')!=boot():
            old=validgen(s['fallback'])
            genfiles(A/old)
            req(readstate(old)['mode']=='local','回退版本异常。')
            select(old)
            (A/'confirmed').unlink(missing_ok=True)

def local_state():
    owned_service()
    no_pending()
    s=effective(readstate())
    local_required(s)
    return s
def owned_service():
    owned()
    path=ctl('show','-p','FragmentPath','--value',UNIT.name).stdout.strip()
    drop=ctl('show','-p','DropInPaths','--value',UNIT.name).stdout.strip()
    req(path==str(UNIT) and not drop,'服务单元路径/覆盖异常；拒绝接管。')
def serve():
    # ExecStart never takes manager lock (systemctl waits for this process).
    owned();g=current();s=readstate(g);req(s['selected'],'请先添加节点。')
    if s['mode']!='local':
        # The temporary boot id prevents accidental TUN on subsequent reboots.
        if s.get('boot')!=boot():g=validgen(s['fallback'])
        else:
            guard=pending()
            req((guard and guard['new']==g and guard['boot']==boot() and time.monotonic()<guard['deadline']) or (A/'confirmed').exists() and safeget(A/'confirmed')==g,'TUN 未获有效授权。')
    genfiles(A/g)
    cfg=A/g/'config.json';trusted(cfg);trusted(A/'core')
    os.execv(str(A/'core'),['sing-box','run','-c',str(cfg)])

def tun_targets(s):
    nets=cidrs(','.join(s['include'])) if s['mode']=='split' else ['192.0.2.0/24','2001:db8::/32']
    excludes=list(map(ipaddress.ip_network,s['exclude']));ans=[]
    for item in nets:
        net=ipaddress.ip_network(item);size=net.num_addresses
        # Only ask the kernel to look up a route; no packet goes to the probe address.
        choices=[net.network_address+min(i,size-1) for i in (1,17,size//2,max(0,size-2),0)]
        addr=next((p for p in choices if not any(p.version==e.version and p in e for e in excludes)),None)
        req(addr is not None,'找不到未被排除的路由验证地址，拒绝试用。')
        probe=str(addr)
        r=run('ip','-j','-'+str(addr.version),'route','get',probe,check=False)
        reachable=r.returncode==0 and bool(json.loads(r.stdout)[0].get('dev'))
        if not reachable:req(s['mode']=='global' and r.returncode!=0 and 'unreachable' in r.stderr.lower(),'无法确认切换前基础路由。')
        ans.append(dict(ip=probe,required=reachable))
    req(any(x['required'] for x in ans),'没有可验证的出站地址族。');return ans
def verify_tun_path(s):
    r=run('ip','-j','-d','link','show','dev','dzsb0');links=json.loads(r.stdout)
    req(len(links)==1 and links[0].get('ifname')=='dzsb0' and 'UP' in links[0].get('flags',[]) and links[0].get('linkinfo',{}).get('info_kind')=='tun','TUN 接口未正确建立。')
    count=0
    for p in s['probes']:
        addr=ipaddress.ip_address(p['ip'])
        rr=run('ip','-j','-'+str(addr.version),'route','get',str(addr),check=False)
        if rr.returncode!=0 and not p['required'] and 'unreachable' in rr.stderr.lower():continue
        req(rr.returncode==0 and bool(rr.stdout.strip()),'TUN 目的路由不可达。')
        routes=json.loads(rr.stdout)
        req(len(routes)==1 and routes[0].get('dev')=='dzsb0','目的路由未经过 dzsb0，拒绝保留 TUN。');count+=1
    req(count>0,'未能验证任何 TUN 路由。')

def ssh_end(x):
    host,pt=x.rsplit(':',1);host=host.strip('[]')
    addr=ipaddress.ip_address(host)
    if isinstance(addr,ipaddress.IPv6Address) and addr.ipv4_mapped:addr=addr.ipv4_mapped
    return str(addr),int(pt)
def ssh_session():
    # SSH_CONNECTION alone can be stale; match it to established kernel sockets.
    try:
        a,b,c,d=os.environ.get('SSH_CONNECTION','').split()
        peer=(str(ipaddress.ip_address(a)),int(b));local=(str(ipaddress.ip_address(c)),int(d))
        req(1<=peer[1]<=65535 and 1<=local[1]<=65535,'SSH 元信息异常。')
        matches=[]
        for line in run('ss','-Hnt','state','established').stdout.splitlines():
            w=line.split()
            if len(w)<4:continue
            l=ssh_end(w[-2]);r=ssh_end(w[-1])
            if l==local:matches.append(list(r))
        if list(peer) in matches:return dict(peer=peer[0],port=peer[1],host=local[0],ssh=local[1],existing=matches)
    except (ValueError,OSError):pass
    return None
def ipj(f,*args):
    return json.loads(run('ip','-j','-'+f,*args).stdout)
def tun_probe(node):
    sess=ssh_session();req(sess,'未验证当前 SSH TCP 连接；保留 SSH_CONNECTION，且从有备用控制台的 SSH 会话操作。')
    req(Path('/dev/net/tun').is_char_device(),'无 /dev/net/tun。')
    conflicts()
    links=json.loads(run('ip','-j','-d','link','show').stdout)
    forbidden={'tun','wireguard','vrf','veth','bridge','vxlan','gre','ipip','sit','xfrm','macvlan','ipvlan'}
    req(not any(x.get('ifname')=='dzsb0' or x.get('linkinfo',{}).get('info_kind') in forbidden for x in links),'现有 TUN/VPN/容器网络或桥接拓扑，不自动切换。')
    # This manager supports a simple single-host network, not a router or a VM host.
    for path in ('/proc/sys/net/ipv4/ip_forward','/proc/sys/net/ipv6/conf/all/forwarding'):
        req(not Path(path).exists() or Path(path).read_text().strip()=='0','检测到转发/网关用途，不启用 TUN。')
    reserved=['0.0.0.0/8','10.0.0.0/8','100.64.0.0/10','127.0.0.0/8','169.254.0.0/16','172.16.0.0/12','192.168.0.0/16','224.0.0.0/4','240.0.0.0/4','::/128','::1/128','fc00::/7','fe80::/10','ff00::/8']
    reserved+= [str(ipaddress.ip_network(x[0])) for x in sess['existing']]
    lots=[ipaddress.ip_network('198.18.75.0/30'),ipaddress.ip_network('fd57:7a9e:1133::/126')]
    # Refuse custom policies, active routing-table collisions and overlapping local links.
    for fam in ('4','6'):
        rules=ipj(fam,'rule','show')
        req(all(str(x.get('table')) in ('main','local','default','253','254','255') and int(x.get('priority',-1)) in (0,32766,32767) and x.get('src','all')=='all' for x in rules),'已有自定义策略路由，不启用 TUN。')
        routes=ipj(fam,'route','show','table','all')
        for r in routes:
            req(str(r.get('table','main')) in ('main','default','local','253','254','255'),'已有非标准路由表，不启用 TUN。')
            dest=r.get('dst','default')
            if dest=='default':continue
            try:n=ipaddress.ip_network(dest,strict=False)
            except ValueError:raise ValueError('无法识别已有系统路由。') from None
            req(not any(n.version==q.version and n.overlaps(q) for q in lots),'TUN 地址与已有网段重叠。')
            reserved.append(str(n))
    dns=[x.split()[1] for x in Path('/etc/resolv.conf').read_text().splitlines() if len(x.split())>=2 and x.split()[0]=='nameserver']
    # systemd-resolved's stub does not identify the real upstreams: don't promise DNS-direct unless known.
    if any(ipaddress.ip_address(x.split('%')[0]).is_loopback for x in dns):
        rr=run('resolvectl','dns').stdout
        extra=[w for line in rr.splitlines() for w in line.partition(': ')[2].split() if is_ip(w.split('%')[0])]
        req(extra,'无法识别本机 DNS 上游；拒绝 TUN。');dns+=extra
    req(dns,'无可验证的 DNS 上游。')
    reserved += [str(ipaddress.ip_network(x.split('%')[0])) for x in dns]
    try:
        ips=list(dict.fromkeys(x[4][0].split('%')[0] for x in socket.getaddrinfo(node['server'],node['server_port'],type=socket.SOCK_STREAM)))
    except OSError:raise ValueError('无法在切换前解析节点。') from None
    req(bool(ips),'无法解析节点。')
    viable=[]
    for addr in ips:
        x=run('ip','-j','route','get',addr,check=False)
        if x.returncode==0 and json.loads(x.stdout)[0].get('dev') not in ('lo','dzsb0',None):viable.append(addr)
    req(viable,'节点没有可验证的外发路由。')
    reserved += [str(ipaddress.ip_network(x)) for x in ips]
    dev=ipj(str(ipaddress.ip_address(sess['peer']).version),'route','get',sess['peer'])[0].get('dev')
    req(dev and dev not in ('lo','dzsb0'),'管理连接不是可保护的直连路由。')
    # Also exempt remote IPs currently connected to other services; new Internet-facing
    # inbound clients cannot be predicted. Operator must not use this mode on a public server.
    for line in run('ss','-Hnt','state','established').stdout.splitlines():
        w=line.split()
        if len(w)>=4:
            try:reserved.append(str(ipaddress.ip_network(ssh_end(w[-1])[0])))
            except ValueError:raise ValueError('无法保护已有连接，拒绝 TUN。') from None
    return sess,dev,viable[0],sorted(set(reserved))
def check_split(include,excluded):
    for dest in include:
        n=ipaddress.ip_network(dest)
        req(not any(n.version==x.version and n.subnet_of(x) for x in map(ipaddress.ip_network,excluded)),'分流清单中的网段完全在直连保护范围内。')
def system_guard(name):
    return run('systemd-run','--quiet','--collect','--unit=dz-sb-rb-'+name,'--on-active=120s','--timer-property=AccuracySec=1s',str(A/'manager'),'--rollback',name)
def change_tun(mode,include,verified):
    owned_service();no_pending();s=readstate();local_required(s);req(active() and s['selected'],'须先启动并验证本地代理。')
    req(instance()==verified,'测试后服务或配置发生变化，请重新验证。')
    sess,dev,lit,exc=tun_probe(s['nodes'][s['selected']]);check_split(include,exc)
    old=current()
    if s['mode']!='local':old=stage(localize(s));select(old)
    s.update(mode=mode,include=include,exclude=exc,lit=lit,boot=boot(),fallback=old)
    s['probes']=tun_targets(s)
    new=stage(s);ident=secrets.token_hex(8)
    rec=dict(old=old,new=new,id=ident,deadline=time.monotonic()+120,boot=boot(),session=sess,dev=dev)
    put(A/'pending',js(rec))
    try:
        system_guard(ident)
        req(ctl('is-active','--quiet','dz-sb-rb-'+ident+'.timer',check=False).returncode==0,'独立回退定时器未生效。')
        select(new);restart_verify();verify_tun_path(s)
        req(ipj(str(ipaddress.ip_address(sess['peer']).version),'route','get',sess['peer'])[0].get('dev')==dev,'管理路由已变化。')
    except BaseException:
        rollback(ident);raise
    note('warn',f"试用已开启。剩余约 {max(0,int(rec['deadline']-time.monotonic()))} 秒。请从同一管理 IP 新开 SSH 连接（关闭连接复用）执行：")
    print('sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager --confirm')
def rollback(ident=None):
    owned();r=pending()
    if ident is not None and (not r or r['id']!=ident):return
    if r:
        validgen(r['old'])
        genfiles(A/r['old'])
        select(r['old'])
        if r['boot']==boot() or active():restart_verify()
        (A/'pending').unlink();(A/'confirmed').unlink(missing_ok=True)
    else:
        s=readstate()
        if s['mode']!='local':
            genfiles(A/validgen(s['fallback']));select(s['fallback'])
            if active():restart_verify()
            (A/'confirmed').unlink(missing_ok=True)
def confirm():
    owned_service();r=pending();req(r and r['boot']==boot() and time.monotonic()<r['deadline'] and current()==r['new'] and active(),'没有有效的 TUN 试用，或已经回退。')
    sess=ssh_session();a=r['session']
    req(sess and all(sess[k]==a[k] for k in ('host','ssh','peer')) and [sess['peer'],sess['port']] not in a['existing'],'必须从试用后新建的独立 SSH 连接确认。')
    req(ipj(str(ipaddress.ip_address(sess['peer']).version),'route','get',sess['peer'])[0].get('dev')==r['dev'],'管理路由不符合直连预期。')
    try:verify_tun_path(readstate())
    except BaseException:rollback(r['id']);raise
    put(A/'confirmed',r['new']);(A/'pending').unlink()
    prune_history()
    note('ok','已确认。重启主机仍回到本地代理；可随时 --local。')

# Signed, file-only SagerNet installer. No APT writes, package hooks or service actions.
import hashlib, http.client, os, pathlib, re, shutil, stat, subprocess, sys, tarfile, tempfile, time
import urllib.parse, urllib.request, urllib.error, ssl
from email.utils import parsedate_to_datetime

_SB_PIN = '2C317FBD5D886B4E89BAE8DA6D9152172A2B2F0C'
_SB_REPO = 'https://packages.sagernet.org/deb/'
_SB_KEY = 'https://packages.sagernet.org/gpg.key'
_SB_HOSTS = {'packages.sagernet.org','github.com','release-assets.githubusercontent.com','objects.githubusercontent.com'}

def _sb_arch():
    values = dict(line.rstrip().split('=', 1) for line in pathlib.Path('/etc/os-release').read_text().splitlines() if '=' in line)
    if values.get('ID','').strip('"') not in ('debian','ubuntu'):
        raise RuntimeError('自动安装仅支持 Debian / Ubuntu；未更改系统。')
    arch = subprocess.check_output(['/usr/bin/dpkg','--print-architecture'], text=True, timeout=10).strip()
    if arch not in ('amd64','arm64'): raise RuntimeError('自动安装仅支持 amd64 / arm64。')
    return arch

def _sb_display(n):
    if n < 1024: return f'{n} B'
    return (f'{n/1024:.1f} KiB' if n < 1024**2 else f'{n/1024**2:.1f} MiB')

def _sb_interactive():
    return sys.stderr.isatty() and 'NO_COLOR' not in os.environ and os.environ.get('TERM') != 'dumb'

def _sb_progress(label, done, total, final=False):
    interactive = _sb_interactive()
    if total:
        pct = min(100, done * 100 // total)
        bar = ('[' + '#' * (pct//5) + '-' * (20-pct//5) + '] ') if interactive else ''
        msg = f'{label}  {bar}{pct}%  {_sb_display(done)} / {_sb_display(total)}'
    else:
        msg = f'{label}  已下载 {_sb_display(done)}（总量未知）'
    print(('\r' if interactive else '') + msg, file=sys.stderr, end=('' if interactive and not final else '\n'), flush=True)

def _sb_url_ok(url):
    p = urllib.parse.urlsplit(url)
    if p.scheme != 'https' or p.hostname not in _SB_HOSTS or p.port not in (None,443) or p.username or p.password:
        raise RuntimeError('软件源重定向到了未授权的地址。')

class _SBRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _sb_url_ok(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)

def _sb_get(url, out, label, cap, size=None, digest=None):
    _sb_url_ok(url)
    if size is not None and not 0 < size <= cap: raise RuntimeError('软件源文件大小超出限制。')
    h, done, last = hashlib.sha256(), 0, time.monotonic()
    op = urllib.request.build_opener(_SBRedirect())
    req = urllib.request.Request(url, headers={'User-Agent':'dz-notes-sing-box/1','Accept-Encoding':'identity'})
    print(f'连接官方软件源，获取{label}…',file=sys.stderr,flush=True)
    try:
        response=op.open(req,timeout=45)
    except urllib.error.HTTPError as err:
        raise RuntimeError(f'{label}下载失败，软件源返回 HTTP {err.code}。') from None
    except (urllib.error.URLError,OSError) as err:
        reason=getattr(err,'reason',err)
        if isinstance(reason,socket.gaierror):detail='域名解析失败，请检查 DNS'
        elif isinstance(reason,TimeoutError):detail='连接超时，请检查服务器外网访问'
        elif isinstance(reason,ssl.SSLCertVerificationError):detail='证书校验失败，请检查 CA 和系统时间'
        else:detail='请检查外网连接与 HTTPS 代理'
        raise RuntimeError(f'{label}下载失败，{detail}。') from None
    with response as res, out.open('xb') as f:
        header = res.headers.get('Content-Length')
        total = size if size is not None else (int(header) if header is not None else None)
        if total is not None and not 0 < total <= cap: raise RuntimeError('软件源文件大小异常。')
        if header is not None and int(header) != total: raise RuntimeError('软件源长度与签名索引不符。')
        if _sb_interactive(): _sb_progress(label,0,total)
        while True:
            block = res.read(128*1024)
            if not block: break
            done += len(block)
            if done > (total or cap): raise RuntimeError('软件源传输的内容过长。')
            f.write(block); h.update(block)
            now = time.monotonic()
            if now-last >= (0.15 if _sb_interactive() else 5):
                _sb_progress(label, done, total); last=now
        if not done or total is not None and done != total: raise RuntimeError('软件源传输不完整。')
        if digest is not None and h.hexdigest() != digest: raise RuntimeError('软件源 SHA-256 校验失败。')
        _sb_progress(label,done,total,True)

def _sb_release(w):
    home=w/'gpg'; home.mkdir(0o700)
    base=['/usr/bin/gpg','--batch','--no-options','--no-autostart','--homedir',str(home),'--no-auto-key-retrieve']
    def run(*args):
        p=subprocess.run(base+list(args),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=30)
        if p.returncode: raise RuntimeError('官方软件源签名验证失败；未安装。')
        return p.stdout.decode('utf-8','replace')
    run('--dearmor','--output',str(w/'vendor.gpg'),str(w/'key'))
    base.extend(['--no-default-keyring','--keyring',str(w/'vendor.gpg'),'--trust-model','always'])
    status=run('--status-fd','1','--output',str(w/'release'),'--decrypt',str(w/'signed'))
    good=[line.split() for line in status.splitlines() if line.startswith('[GNUPG:] VALIDSIG ')]
    bad={'BADSIG','ERRSIG','EXPSIG','EXPKEYSIG','REVKEYSIG','NO_PUBKEY','KEYREVOKED'}
    if (len(good)!=1 or len(good[0])<12 or good[0][-1] != _SB_PIN or good[0][9] not in ('8','9','10','11')
        or any(s.split()[1] in bad for s in status.splitlines() if s.startswith('[GNUPG:] ') and len(s.split())>1)):
        raise RuntimeError('签名无效，或签名者与固定的官方密钥不符。')
    return (w/'release').read_text()

def _sb_index(release, name):
    # Honor the repository's expiry when present; do not silently use expired metadata.
    dates=re.findall(r'^Valid-Until: (.+)$',release,re.M)
    if dates and parsedate_to_datetime(dates[0]).timestamp()<time.time(): raise RuntimeError('软件源签名索引已过期。')
    sec=re.search(r'^SHA256:\n((?: [^\n]+(?:\n|$))+)',release,re.M)
    rows=[l.split() for l in (sec[1].splitlines() if sec else [])]
    rows=[r for r in rows if len(r)==3 and r[2]==name and re.fullmatch('[0-9a-f]{64}',r[0]) and r[1].isdecimal()]
    if len(rows)!=1: raise RuntimeError('签名索引缺少架构或摘要不唯一。')
    return int(rows[0][1]),rows[0][0]

def _sb_package(idx,arch):
    candidates=[]
    for paragraph in re.split(r'\n\s*\n',idx.strip()):
        fields={}
        for line in paragraph.splitlines():
            if line.startswith((' ','\t')) or ': ' not in line: continue
            key,val=line.split(': ',1)
            if key in fields: raise RuntimeError('软件包索引字段重复。')
            fields[key]=val
        v=fields.get('Version',''); m=re.fullmatch(r'1\.14\.(0|[1-9][0-9]{0,5})',v)
        if fields.get('Package')=='sing-box' and fields.get('Architecture')==arch and m:
            fn=fields.get('Filename','')
            if fn!=f'pool/v{v}/sing-box_{v}_linux_{arch}.deb' or not re.fullmatch('[0-9a-f]{64}',fields.get('SHA256','')) or not fields.get('Size','').isdecimal():
                raise RuntimeError('正式版软件包路径或摘要不符合预期。')
            candidates.append((int(m[1]),v,fn,int(fields['Size']),fields['SHA256']))
    if not candidates: raise RuntimeError('官方索引没有兼容的 1.14.x 稳定版；未安装。')
    candidates.sort(reverse=True)
    if len(candidates)>1 and candidates[0][0]==candidates[1][0]:raise RuntimeError('软件包版本重复。')
    return candidates[0][1:]

def _sb_untar(stream, target, arch):
    # Never extract a pathname supplied by the tar. Only copy raw bytes of a single regular file.
    seen=False; unpacked=0; count=0
    with tarfile.open(fileobj=stream, mode='r|') as archive:
        for info in archive:
            count+=1;unpacked+=info.size
            path=pathlib.PurePosixPath(info.name)
            if path.is_absolute() or '..' in path.parts or count>8192 or unpacked>512*1024**2:
                raise RuntimeError('软件包包含不安全的路径或超出解包限制。')
            if str(path)!='usr/bin/sing-box':continue
            if seen or not info.isreg() or not 64<=info.size<=256*1024**2:raise RuntimeError('软件包的可执行文件不安全。')
            with archive.extractfile(info) as src, target.open('xb') as wb:
                head=src.read(64)
                machine=62 if arch=='amd64' else 183
                if head[:6]!=b'\x7fELF\x02\x01' or int.from_bytes(head[18:20],'little')!=machine:raise RuntimeError('软件包中的程序架构不匹配。')
                wb.write(head);shutil.copyfileobj(src,wb,length=128*1024)
            if target.stat().st_size!=info.size:raise RuntimeError('可执行文件不完整。')
            seen=True
    if not seen:raise RuntimeError('官方软件包内没有预期的程序。')

def _sb_extract(w,arch):
    with subprocess.Popen(['/usr/bin/dpkg-deb','--fsys-tarfile',str(w/'payload.deb')],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL) as proc:
        try:
            _sb_untar(proc.stdout,w/'binary',arch)
            # Consume the trailing TAR padding; never parse or execute a maintainer script.
            while proc.stdout.read(64*1024):pass
            if proc.wait(timeout=30):raise RuntimeError('软件包无法解包。')
        finally:
            proc.stdout.close()
            if proc.poll() is None:proc.kill()

def fetch_binary(dest: pathlib.Path) -> str:
    """Verify and publish one executable inside caller-owned private staging dir; return version."""
    dest=pathlib.Path(dest); published=None; completed=False
    try:
        st=dest.parent.lstat()
        if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.geteuid() or st.st_mode&0o077 or os.path.lexists(dest):
            raise RuntimeError('目标必须是当前用户独占临时目录中尚不存在的文件。')
        arch=_sb_arch()
        with tempfile.TemporaryDirectory(prefix='sb-download-',dir=dest.parent) as td:
            w=pathlib.Path(td); dist=_SB_REPO+'dists/*/'; name=f'*/binary-{arch}/Packages'
            _sb_get(_SB_KEY,w/'key','发布公钥',128*1024)
            _sb_get(dist+'InRelease',w/'signed','签名清单',1024**2)
            n,h=_sb_index(_sb_release(w),name)
            _sb_get(dist+name,w/'idx','软件包索引',8*1024**2,n,h)
            v,fn,n,h=_sb_package((w/'idx').read_text(),arch)
            _sb_get(_SB_REPO+fn,w/'payload.deb','下载 sing-box',192*1024**2,n,h)
            _sb_extract(w,arch)
            (w/'binary').chmod(0o755); ready=(w/'binary').stat()
            os.link(w/'binary',dest);published=(ready.st_dev,ready.st_ino)
        completed=True; return v
    except RuntimeError:raise
    except TimeoutError:
        raise RuntimeError('官方包传输超时，请检查网络后重试。') from None
    except (ValueError,KeyError,UnicodeError,OSError,subprocess.SubprocessError,tarfile.TarError,EOFError,http.client.HTTPException):
        raise RuntimeError('未能完成官方软件包的下载或校验。请检查网络及 gpg、dpkg-deb 是否可用。') from None
    finally:
        # Even a staging-cleanup failure must not leave a new executable on a reported error.
        if published is not None and not completed:
            try:
                st=dest.lstat()
                if (st.st_dev,st.st_ino)==published:dest.unlink()
            except FileNotFoundError:pass
# Strict, offline share-link decoder; only emit the documented outbound subset.
import base64 as _n64
import binascii as _nbin
import ipaddress as _nip
import json as _njson
import re as _nre
import urllib.parse as _nurl
import unicodedata as _nuc

class _NodeError(ValueError):
    pass

def _n_fail(message):
    raise _NodeError(message)

def _n_text(s, cap, message, space=False):
    if not isinstance(s, str) or not (0 < len(s) <= cap) or any(
        _nuc.category(c)[0] == 'C' or (not space and c.isspace()) for c in s
    ):
        _n_fail(message)
    return s

def _n_server(s):
    _n_text(s,253,'服务器地址或主机名格式不正确。')
    if '%' not in s:
        try:
            return str(_nip.ip_address(s))
        except ValueError:
            pass
    if not s.isascii() or _nre.fullmatch(r'[\d.]+',s) or not all(
        _nre.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?', label)
        for label in s.split('.')
    ):
        _n_fail('服务器地址或主机名格式不正确。')
    return s.lower()

def _n_num(v,lo,hi,err):
    if type(v) is str and _nre.fullmatch(r'[0-9]{1,5}', v):
        v = int(v)
    if type(v) is not int or not lo <= v <= hi:
        _n_fail(err)
    return v

def manual_node(fields: dict) -> dict:
    if type(fields) is not dict or fields.keys() - {
        'type','server','server_port','uuid','transport','tls','server_name','host','path','security','alter_id'
    }:
        _n_fail('节点字段不合法或含不支持的选项。')
    kind=fields.get('type')
    if kind not in ('vless','vmess'):
        _n_fail('仅支持 VLESS 和 VMess 节点。')
    ident=fields.get('uuid')
    if not isinstance(ident,str) or not _nre.fullmatch(r'[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}', ident):
        _n_fail('节点 UUID 格式不正确。')
    out=dict(type=kind,tag='proxy',server=_n_server(fields.get('server')),
             server_port=_n_num(fields.get('server_port'),1,65535,'端口应为 1 到 65535 的整数。'),uuid=ident.lower())
    if kind=='vmess':
        cipher=fields.get('security','auto')
        if cipher not in ('auto','aes-128-gcm','chacha20-poly1305'):
            _n_fail('不支持此 VMess 加密选项。')
        out.update(security=cipher,alter_id=_n_num(fields.get('alter_id',0),0,0,'仅支持 AEAD VMess（alter_id 为零）。'))
    elif 'security' in fields or 'alter_id' in fields:
        _n_fail('VLESS 不能使用 VMess 专属字段。')
    tls=fields.get('tls',False)
    if type(tls) is not bool or not tls and 'server_name' in fields:
        _n_fail('TLS 或 SNI 选项无效。')
    if tls:
        out['tls']={'enabled':True,'insecure':False}
        if 'server_name' in fields:
            out['tls']['server_name']=_n_server(fields['server_name'])
    transport=fields.get('transport','tcp')
    if transport not in ('ws','tcp'):
        _n_fail('仅支持普通 TCP 和 WebSocket。')
    if transport=='ws':
        path=_n_text(fields.get('path','/'),2048,'WebSocket 路径不合法。')
        if not path.startswith('/') or not path.isascii() or any(c in path for c in ('\\','#')):
            _n_fail('WebSocket 路径不合法。')
        tr=dict(type='ws',path=path)
        if 'host' in fields:
            # WS Host header: single DNS/IP authority, no credentials, ports optional.
            h=_n_text(fields['host'],260,'WebSocket Host 不合法。')
            m=_nre.fullmatch(r'(?:\[([A-Fa-f0-9:./]+)\]|([A-Za-z0-9.-]+))(?::([0-9]{1,5}))?',h)
            if not m or (m[1] and ':' not in m[1]):
                _n_fail('WebSocket Host 不合法。')
            _n_server(m[1] or m[2])
            if m[3]:
                _n_num(m[3],1,65535,'WebSocket Host 端口不合法。')
            tr['headers']={'Host':h}
        out['transport']=tr
    elif 'path' in fields or 'host' in fields:
        _n_fail('只有 WebSocket 模式可以设置 Host 和路径。')
    return out

def _n_unique(items):
    d={}
    for key,value in items:
        if key in d:
            _n_fail('节点包含重复字段。')
        d[key]=value
    return d

def _n_ws_tls(f, path, host, sni):
    for k,v in (('path',path),('host',host),('server_name',sni)):
        if v != '':
            f[k]=v
    return manual_node(f)

def _n_parse_vless(text):
    u=_nurl.urlsplit(text)
    if u.path or u.netloc.count('@') != 1 or u.password is not None or not u.port or not u.hostname:
        _n_fail('VLESS 节点地址格式不正确。')
    authority=u.netloc.split('@',1)[1]
    if not _nre.fullmatch(r'(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+):[0-9]{1,5}',authority):
        _n_fail('VLESS 地址应显式包含主机与端口。')
    if _nre.search(r'%(?![0-9A-Fa-f]{2})',text):
        _n_fail('链接的百分号编码不正确。')
    if u.fragment:
        _n_text(_nurl.unquote(u.fragment,errors='strict'),256,'节点备注格式不正确。',True)
    q=_n_unique(_nurl.parse_qsl(u.query,keep_blank_values=True,strict_parsing=True,max_num_fields=16,errors='strict'))
    if q.keys()-{'type','security','encryption','path','host','sni','headerType','flow'}:
        known={'fp','alpn','pbk','sid','spx','serviceName','allowInsecure','packetEncoding'}
        unsupported=sorted(q.keys() & known)
        _n_fail('VLESS 链接含不支持的字段'+(' '+', '.join(unsupported) if unsupported else '')+'。')
    if q.get('security','none') not in ('tls','none') or q.get('encryption','none')!='none' or q.get('flow','')!='' or q.get('headerType','none') not in ('none',''):
        _n_fail('不支持该 VLESS 安全、传输伪装或流控选项。')
    f=dict(type='vless',uuid=u.username,server=u.hostname,server_port=u.port,
           transport=q.get('type','tcp'),tls=q.get('security')=='tls')
    return _n_ws_tls(f,q.get('path',''),q.get('host',''),q.get('sni',''))

def _n_parse_vmess(text):
    raw=text[len('vmess://'):]
    if not _nre.fullmatch(r'[a-zA-Z0-9+/_-]+={0,2}',raw) or ('=' in raw and len(raw)%4):
        _n_fail('VMess 链接 Base64 格式不正确。')
    if any(c in raw for c in '-_') and any(c in raw for c in '+/'):
        _n_fail('VMess 链接 Base64 字符集混用。')
    data=_n64.b64decode(raw+'='*(-len(raw)%4),altchars=b'-_',validate=True)
    v=_njson.loads(data.decode('utf-8'),object_pairs_hook=_n_unique)
    if type(v) is not dict or v.keys()-{'v','ps','add','port','id','aid','scy','net','type','host','path','tls','sni','alpn','fp'}:
        _n_fail('VMess 配置格式无效或含不支持的字段。')
    if v.get('v','2') not in ('2',2) or v.get('type','none') not in ('none','') or v.get('tls','') not in ('tls','none','') or v.get('alpn','')!='' or v.get('fp','')!='':
        _n_fail('不支持该 VMess 版本、TLS 扩展或传输伪装。')
    if v.get('ps','')!='':
        _n_text(v['ps'],256,'节点备注格式不正确。',True)
    f=dict(type='vmess',uuid=v.get('id'),server=v.get('add'),server_port=v.get('port'),
           transport=v.get('net','tcp'),security=v.get('scy','auto'),alter_id=v.get('aid',0),tls=v.get('tls')=='tls')
    return _n_ws_tls(f,v.get('path',''),v.get('host',''),v.get('sni',''))

def parse_link(text: str) -> dict:
    _n_text(text,16384,'节点链接有空格、控制字符、过长或为空。')
    try:
        if text.startswith('vless://'):
            return _n_parse_vless(text)
        if text.startswith('vmess://'):
            return _n_parse_vmess(text)
        _n_fail('仅支持 vless:// 和 vmess:// 节点链接。')
    except _NodeError:
        raise
    except (ValueError,TypeError,OverflowError,RecursionError,_nbin.Error):
        pass
    # Raise outside exception handler; traceback never contains decoder input.
    _n_fail('节点链接解码失败，请检查编码或字段。')
def digest(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        while True:
            b=f.read(1048576)
            if not b:break
            h.update(b)
    return h.hexdigest()
PACKAGES={'curl':'curl','gpg':'gnupg','dpkg':'dpkg','dpkg-deb':'dpkg','systemctl':'systemd',
          'systemd-run':'systemd','journalctl':'systemd','pgrep':'procps','ip':'iproute2','ss':'iproute2'}

def missing_packages():
    missing={pkg for name,pkg in PACKAGES.items() if not shutil.which(name)}
    if not Path('/etc/ssl/certs/ca-certificates.crt').is_file():missing.add('ca-certificates')
    return sorted(missing)

def verify_tools():
    missing=missing_packages()
    req(not missing,'缺少依赖，请执行 sudo apt-get install '+' '.join(missing))

def deps():
    req(sys.version_info>=(3,9),'需要 Python 3.9 或更高版本。')
    req(os.geteuid()==0,'请使用 sudo bash dz-singbox.sh，预览可免 sudo。')
    raw=Path('/etc/os-release').read_text()
    req(re.search(r'^ID=["\']?(debian|ubuntu)["\']?$',raw,re.M) and Path('/run/systemd/system').is_dir(),'仅支持使用 systemd 的 Debian/Ubuntu 主机。')

def checked_meta():
    meta=json.loads(safeget(A/'meta'))
    for name in ('core','manager'):
        trusted(A/name)
        req(digest(A/name)==meta[name],'核心或管理脚本被修改，拒绝覆盖。')
    if (A/'core.prev').exists():
        trusted(A/'core.prev')
        req(digest(A/'core.prev')==meta.get('prev'),'历史核心校验失败。')
    return meta

def replace_program(name,source,meta):
    # Keep the old inode and metadata until the new version passes verification.
    target=A/name
    with tempfile.TemporaryDirectory(prefix='.swap-',dir=A) as td:
        tmp=Path(td)
        os.link(target,tmp/'old')
        os.link(A/'meta',tmp/'meta')
        previous=A/'core.prev'
        backed=previous.exists()
        if backed and name=='core':os.link(previous,tmp/'previous')
        was=name=='core' and active()
        try:
            if name=='core':
                os.link(target,tmp/'backup')
                os.replace(tmp/'backup',previous)
            os.replace(source,target)
            syncdir(A)
            if was:restart_verify()
            put(A/'meta',js(meta))
        except BaseException:
            os.replace(tmp/'old',target)
            if name=='core':
                if backed:os.replace(tmp/'previous',previous)
                else:previous.unlink(missing_ok=True)
            os.replace(tmp/'meta',A/'meta')
            syncdir(A)
            if was:restart_verify()
            raise

def update_manager():
    local_state()
    m=checked_meta()
    data=Path(__file__).read_bytes()
    h=hashlib.sha256(data).hexdigest()
    if h==m['manager']:
        note('ok','管理脚本与本次运行的文件一致。')
        return
    with tempfile.TemporaryDirectory(prefix='.mgr-',dir=A) as td:
        p=Path(td)/'manager'
        put(p,data,0o700)
        req(run(str(p),'--version').stdout.strip()==VERSION,'管理脚本自检失败。')
        m.update(manager=h,manager_version=VERSION)
        replace_program('manager',p,m)
    note('ok','已更新管理脚本至 '+VERSION+'，无需重启服务。')

def change_core(revert=False):
    local_state()
    conflicts()
    m=checked_meta()
    with tempfile.TemporaryDirectory(prefix='.fetch-',dir=A) as d:
        p=Path(d)/'binary'
        if revert:
            req('prev' in m and (A/'core.prev').exists(),'没有可回退的核心。')
            os.link(A/'core.prev',p)
            ver=m.get('prev_version')
            if not ver:
                match=re.search(r'sing-box version (1\.14\.\d+)\b',run(p,'version').stdout)
                req(match,'无法识别旧核心版本。')
                ver=match[1]
        else:
            verify_tools()
            ver=fetch_binary(p)
            req(tuple(map(int,ver.split('.')))>=tuple(map(int,m['version'].lstrip('v').split('.'))),'拒绝自动降级。')
        h=digest(p)
        if h==m['core']:
            note('ok','核心已经是该版本 '+ver)
            return
        checkcfg(A/current()/'config.json',p)
        m.update(prev=m['core'],prev_version=m['version'],version=ver,core=h)
        replace_program('core',p,m)
    note('ok','当前核心版本 '+ver)

def regmeta(ver):
    return dict(version=ver,manager_version=VERSION,core=digest(A/'core'),manager=digest(A/'manager'))

def install(local_port=10808):
    global A
    verify_tools()
    conflicts()
    socket_free(local_port)
    req(not os.path.lexists(A),'已安装或目录已存在，未覆盖。')
    req(not os.path.lexists(UNIT),'同名 systemd 单元已存在，未改动。')
    u=ctl('show','-p','LoadState','--value',UNIT.name,check=False)
    req(u.stdout.strip()=='not-found','已存在同名单元或无法判断归属。')
    trusted(A.parent,'dir')
    with tempfile.TemporaryDirectory(prefix='.dz-sb-install-',dir=A.parent) as d:
        work=Path(d)/'app';work.mkdir(mode=0o700)
        print('[2/5] 下载并校验官方 1.14.x 核心…',flush=True)
        p=work/'core';ver=fetch_binary(p)
        print('[3/5] 校验初始配置并注册 systemd 服务…',flush=True)
        put(work/'manager',Path(__file__).read_bytes(),0o700);put(work/'owner',MARK)
        old=A
        try:
            A=work
            select(stage(dict(empty(),port=local_port),p));put(A/'meta',js(regmeta(ver)))
        finally:A=old
        req(not os.path.lexists(A),'安装目录被并发占用。');work.rename(A);syncdir(A.parent)
        created=None
        try:
            fd=os.open(UNIT,os.O_EXCL|os.O_CREAT|os.O_WRONLY|os.O_NOFOLLOW,0o644)
            created=os.fstat(fd)
            with os.fdopen(fd,'w') as f:f.write(unit());f.flush();os.fsync(f.fileno())
            syncdir(UNIT.parent);ctl('daemon-reload');owned_service()
        except BaseException:
            # Only undo files whose current content identifies this exact unit.
            if created and UNIT.is_file() and os.path.samestat(created,UNIT.lstat()) and UNIT.read_text()==unit():UNIT.unlink();ctl('daemon-reload',check=False)
            A.rename(work);raise
    note('ok','核心 '+ver+' 已安装。尚未启动；下一步添加节点。')
def genfiles(g):
    trusted(g,'dir');expected={'state','config.json','seal'}
    req(set(x.name for x in g.iterdir())==expected,'配置版本内有非管理文件。')
    for x in expected:trusted(g/x)
    req(safeget(g/'seal')==hashlib.sha256((g/'state').read_bytes()+(g/'config.json').read_bytes()).hexdigest(),'发现手工编辑的配置版本，不删除。')
    return [g/x for x in expected]
def inventory():
    owned()
    files=[];dirs=[]
    allow={'core','core.prev','manager','meta','owner','current','confirmed','pending','health','snapshot'}
    for x in A.iterdir():
        if x.name in allow:trusted(x);files.append(x)
        elif re.fullmatch(GEN,x.name):files+=genfiles(x);dirs.append(x)
        else:raise ValueError('存在未知文件；未删除。请先人工核对目录。')
    meta=json.loads(safeget(A/'meta'))
    req(meta['core']==digest(A/'core') and meta['manager']==digest(A/'manager') and (not (A/'core.prev').exists() or meta.get('prev')==digest(A/'core.prev')),'发现非管理核心/脚本文件，拒绝删除。')
    return files,dirs
def uninstall():
    files,dirs=inventory();owned_service();no_pending()
    stat0=ctl('is-enabled',UNIT.name,check=False).stdout.strip()
    req(stat0 in ('enabled','disabled'),'单元的启用状态异常，未删除。')
    if active():ctl('stop',UNIT.name)
    req(not active(),'服务未停止，未删除。')
    if stat0=='enabled':ctl('disable',UNIT.name)
    UNIT.unlink();syncdir(UNIT.parent);ctl('daemon-reload')
    for x in files:x.unlink()
    for d in dirs:d.rmdir()
    A.rmdir()
    note('ok','已卸载专属单元、核心、节点和本工具备份；未删除系统 sing-box、APT 源或防火墙规则。')
@contextlib.contextmanager
def lock():
    f=Path('/run/lock/dz-sb-client-v1.lock')
    fd=os.open(f,os.O_NOFOLLOW|os.O_CREAT|os.O_RDWR,0o600)
    try:
        s=os.fstat(fd);req(stat.S_ISREG(s.st_mode) and s.st_uid==0 and not s.st_mode&0o077,'管理锁归属异常。')
        # Do not prompt while holding this lock: the rollback timer needs it too.
        fcntl.flock(fd,fcntl.LOCK_EX)
        yield
    finally:os.close(fd)
def service(action):
    owned_service();no_pending();s=readstate()
    if action=='stop':
        if active():ctl('stop',UNIT.name)
        if s['mode']!='local':select(s['fallback']);(A/'confirmed').unlink(missing_ok=True)
        return
    if action=='disable':ctl('disable',UNIT.name);return
    local_required(s);req(s['selected'],'先添加节点。');conflicts()
    if action=='enable':ctl('enable',UNIT.name);return
    req(action in ('start','restart'),'无效服务动作。')
    if not active():socket_free(s['port'])
    restart_verify(action)
def secret(p):
    req(sys.stdin.isatty(),'含节点资料的操作只接受交互终端，无回显；不接受管道。')
    import warnings
    with warnings.catch_warnings():
        warnings.simplefilter('error',getpass.GetPassWarning)
        try:return getpass.getpass(p)
        except getpass.GetPassWarning:raise ValueError('终端无法关闭回显，已拒绝录入。') from None

def width(s):return sum(2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s if not unicodedata.combining(c))
def clip(s,n):
    s=''.join(c for c in s if c.isprintable())
    if width(s)<=n:return s
    v=''
    for c in s:
        if width(v+c+'~')>n:break
        v+=c
    return v+'~'
def cols():return max(8,min(58,shutil.get_terminal_size((58,24)).columns))
def colors():return sys.stdout.isatty() and 'NO_COLOR' not in os.environ and os.environ.get('TERM','')!='dumb'
def paint(s,key):
    c={'accent':'96','ok':'92','warn':'93','bad':'91','dim':'90','txt':'0'}[key]
    return '\x1b['+c+'m'+s+'\x1b[0m' if colors() else s
def note(lev,s):
    prefix={'warn':'[!] ','bad':'[×] ','ok':'[+] '}[lev]
    print(paint(prefix+s,lev))


def history():
    return sorted((p for p in A.iterdir() if re.fullmatch(GEN,p.name)),
                  key=lambda p:p.lstat().st_mtime_ns,reverse=True)

def prune_history(limit=HISTORY_LIMIT):
    # A pinned snapshot, the live generation and its recovery targets always win.
    try:
        keep={current()}
        if (A/'snapshot').exists():keep.add(validgen(safeget(A/'snapshot').strip()))
        r=pending()
        if r:keep.update((r['old'],r['new']))
        s=readstate()
        if s['mode']!='local':keep.add(validgen(s['fallback']))
        others=[p for p in history() if p.name not in keep]
        for p in others[limit:]:
            for f in genfiles(p):f.unlink()
            p.rmdir()
    except (OSError,ValueError,KeyError):
        note('warn','历史清理未完成，已跳过异常文件。请检查安装目录。')

def backups():
    s=local_state()
    snap=safeget(A/'snapshot').strip() if (A/'snapshot').exists() else None
    print('本机快照：'+('已保存' if snap else '无')+'。快照和历史包含节点凭据。')
    k=choose('1 保存快照 / 2 恢复版本 / 3 清理历史 / 4 删除快照','1234')
    if k=='1':
        if snap:confirm_word('覆盖已有快照','SAVE')
        with lock():
            local_state()
            genfiles(A/current())
            put(A/'snapshot',current())
        note('ok','已固定当前配置，卸载时会一并删除。')
    if k=='2':
        old=current()
        paths=[p for p in history() if p.name!=old and readstate(p.name)['mode']=='local']
        req(paths,'暂无其他本地配置。')
        for i,p in enumerate(paths,1):
            t=readstate(p.name)
            print(i,time.strftime('%Y-%m-%d %H:%M:%S',time.localtime(p.stat().st_mtime)),
                  len(t['nodes']),'个节点',t['port'],'[快照]' if p.name==snap else '')
        path=paths[number(len(paths))-1]
        confirm_word('恢复将替换当前节点和端口，必要时重启服务','RESTORE')
        with lock():
            local_state()
            req(old==current(),'配置已变更，请重新选择。')
            genfiles(path)
            target=readstate(path.name)
            req(target['mode']=='local','仅支持恢复本地模式。')
            apply(target)
        note('ok','已恢复所选配置。')
    if k=='3':
        confirm_word('清理历史版本，保留当前配置及固定快照','CLEAN')
        with lock():
            local_state()
            prune_history(0)
    if k=='4':
        req(snap,'暂无快照。')
        confirm_word('取消固定快照，对应版本仍受历史保留规则管理','DELETE')
        with lock():
            local_state()
            req(safeget(A/'snapshot').strip()==snap,'快照已变化。')
            (A/'snapshot').unlink()
        note('ok','已取消固定。')

def instance():
    return [boot(),current(),running_owned()]

def request_test(portnum,url,scheme):
    try:
        u=urlsplit(url)
        req(u.scheme=='https' and u.hostname and not u.username and not u.password
            and not u.query and not u.fragment and not any(ord(c)<=32 for c in url)
            and u.port!=0,'无效地址')
    except ValueError:
        raise ValueError('仅接受不含凭据、查询参数和片段的 HTTPS 地址。') from None
    start=time.monotonic()
    r=run('curl','--disable','--silent','--fail','--max-time','12','--noproxy','',
          '--proxy',f'{scheme}://127.0.0.1:{portnum}','--proto','=https','-o','/dev/null',
          '-w','%{http_code}','--',url,check=False)
    ms=int(1000*(time.monotonic()-start))
    code=r.stdout.strip()
    if r.returncode or not re.fullmatch('[23][0-9]{2}',code):
        reason={5:'代理地址解析失败',6:'域名解析失败',7:'连接失败，请检查监听端口',
                22:'目标站 HTTP 错误',28:'请求超时',35:'TLS 握手失败',60:'证书校验失败，请检查时钟和 CA',
                97:'代理握手失败'}.get(r.returncode,'请检查节点和目标站')
        return False,f'{reason} (curl {r.returncode})'
    return True,f'HTTP {code} · {ms} ms'

def proxy_test(url='https://example.com/',scheme='socks5h'):
    owned_service()
    key=instance()
    s=readstate()
    req(key[2] and s['selected'],'请先启动代理服务。')
    print(f'经 {scheme} 代理发起 HTTPS 请求…',flush=True)
    ok,result=request_test(s['port'],url,scheme)
    with lock():
        req(instance()==key,'测试期间配置或进程已变化，请重试。')
        put(A/'health',js(dict(key=key,ok=ok,result=result,scheme=scheme,when=int(time.time()))))
    req(ok,'代理请求未通过，'+result)
    note('ok','代理请求成功，'+result)
    return key

def last_test():
    try:
        if (A/'health').exists():
            h=json.loads(safeget(A/'health'))
            if h['key']==instance() and h['key'][2]:
                return (time.strftime('%m-%d %H:%M',time.localtime(h['when']))+' '+h['scheme']+' '+
                        h['result'], 'ok' if h['ok'] else 'bad')
    except (OSError,ValueError,KeyError,TypeError,OverflowError):pass
    return '本次配置未测试','dim'

def test_menu():
    owned_service()
    s=readstate()
    req(active(),'请先启动服务。')
    print('外网测试默认访问 https://example.com/，显示 HTTPS 请求总耗时。')
    k=choose('1 本地监听 / 2 SOCKS5 / 3 HTTP / 4 自定网址 / 5 综合检查','12345')
    if k in ('1','5'):
        checkcfg(A/current()/'config.json')
        pid=running_owned()
        req(pid and f'pid={pid},' in run('ss','-Hlnpt',f"sport = :{s['port']}").stdout and
            Path(f'/proc/{pid}/exe').samefile(A/'core'),'本机监听进程不匹配。')
        note('ok',f"核心配置及本机监听 127.0.0.1:{s['port']} 正常。")
    if k=='4':proxy_test(ask('HTTPS 地址：'))
    if k in ('2','5'):proxy_test()
    if k in ('3','5'):proxy_test(scheme='http')

def usage(s):
    p=s['port']
    print(f"""本机 HTTP    http://127.0.0.1:{p}
本机 SOCKS5  socks5h://127.0.0.1:{p}
本地模式仅影响显式使用代理的应用。一次性测试示例
curl -x socks5h://127.0.0.1:{p} https://example.com/
在自己的电脑上通过 SSH 转发（替换 user@server）
ssh -N -L 127.0.0.1:{p}:127.0.0.1:{p} user@server
再次管理   sudo {MANAGER}
查看状态   sudo {MANAGER} --status
紧急回退   sudo {MANAGER} --local""")


def ask(prompt,hidden=False):
    value=(secret(prompt) if hidden else input(prompt)).strip()
    if value=='0':raise Cancel()
    return value

def field(prompt,validate,default='',hidden=False):
    while True:
        try:return validate(ask(prompt,hidden) or default)
        except ValueError as exc:note('bad',str(exc))

def choose(title,keys,default=''):
    def valid(v):
        req(v in tuple(keys),'请选择列出的编号，0 返回。')
        return v
    return field(title+' / 0 返回 > ',valid,default)

def number(n):
    return field('输入编号，0 返回 > ',lambda v:_n_num(v,1,n,'编号超出范围。'))

def yes(title,default=False):
    while True:
        value=ask(title+(' [Y/n] ' if default else ' [y/N] ')).lower()
        if not value:return default
        if value in ('y','yes','n','no'):return value.startswith('y')
        note('warn','请输入 y 或 n，0 取消。')

def confirm_word(title,word):
    if ask(f'{title}。输入 {word} 确认：')!=word:raise Cancel()

def new_alias(nodes):
    def validate(v):
        label(v)
        req(v not in nodes,'节点别名重复，请换一个。')
        return v
    return field('节点别名（请勿填写凭据、域名或账户）：',validate)

def protocol(n):
    return ' + '.join([n['type'].upper(),n.get('transport',{}).get('type','tcp').upper()]
                      +(['TLS'] if n.get('tls',{}).get('enabled') else []))

def manual():
    kind={'1':'vless','2':'vmess'}[choose('协议 1 VLESS / 2 VMess','12')]
    f=dict(type=kind,server=field('节点主机（隐藏）：',_n_server,hidden=True),
           server_port=field('节点端口：',lambda v:_n_num(v,1,65535,'端口范围 1–65535。')))
    def ident(v):
        return manual_node(dict(f,uuid=v))['uuid']
    f['uuid']=field('UUID（隐藏）：',ident,hidden=True)
    if kind=='vmess':
        f['security']={'1':'auto','2':'aes-128-gcm','3':'chacha20-poly1305'}[
            choose('加密 1 auto（默认）/ 2 AES-GCM / 3 ChaCha20','123','1')]
    f['transport']='ws' if choose('传输 1 TCP（默认）/ 2 WebSocket','12','1')=='2' else 'tcp'
    def optional(key,prompt,default=''):
        def check(v):
            if v:manual_node(dict(f,**{key:v}))
            return v
        v=field(prompt,check,default,True)
        if v:f[key]=v
    if f['transport']=='ws':
        optional('path','WS 路径（隐藏，默认 /）：','/')
        optional('host','WS Host（隐藏，可空）：')
    f['tls']=yes('启用 TLS 证书校验？',True)
    if f['tls']:optional('server_name','SNI（隐藏，可空）：')
    else:note('warn','未启用 TLS，请确认与服务端配置一致。')
    return manual_node(f)

def node_input():
    print('支持 VLESS / VMess（AEAD），TCP / WS，可选 TLS。不支持 Reality、Vision 和 gRPC。')
    if choose('1 分享链接（默认）/ 2 手动填写','12','1')=='2':return manual()
    return field('分享链接（隐藏，仅本机解析，0 返回）：',parse_link,hidden=True)

def commit_nodes(before,after):
    with lock():
        req(local_state()==before,'另一会话已修改配置，请重新操作。')
        apply(after)

def add_nodes():
    before=local_state()
    s=copy.deepcopy(before)
    print('输入 0 取消。敏感字段不回显，别名将公开显示在菜单上。')
    while True:
        req(len(s['nodes'])<64,'节点已达 64 个。')
        name=new_alias(s['nodes'])
        obj=node_input()
        s['nodes'][name]=obj
        if not s['selected']:s['selected']=name
        print('待保存',name,protocol(obj))
        if len(s['nodes'])==64 or not yes('继续添加并一次保存？'):break
    commit_nodes(before,s)
    note('ok',f"已保存 {len(s['nodes'])-len(before['nodes'])} 个节点，当前选中 {s['selected']}。")
    if not active():note('warn','服务尚未启动，可进入「服务 / 开机自启」启动。')

def nodes_menu():
    s=effective(readstate())
    if not s['nodes']:
        if yes('暂无节点，立即添加？',True):add_nodes()
        return
    names=list(s['nodes'])
    for i,n in enumerate(names,1):
        print(f'{i:2d}.',n,protocol(s['nodes'][n]),'[当前]' if n==s['selected'] else '')
    n=names[number(len(names))-1]
    node=s['nodes'][n]
    print(f"{n}   {protocol(node)}   远端端口 {node['server_port']}   主机及凭据已隐藏")
    if s['mode']!='local':
        note('warn','TUN 运行时仅可查看，修改前请切回本地模式。')
        return
    k=choose('1 切换 / 2 重填配置 / 3 重命名 / 4 删除 / 5 测试当前节点','12345')
    if k=='5':
        req(n==s['selected'],'仅测试正在使用的节点，请先切换。')
        if yes('通过当前节点访问 https://example.com/？'):proxy_test()
        return
    before=copy.deepcopy(s)
    if k=='1':
        if n==s['selected']:
            note('ok','已经选中该节点。')
            return
        if active() and not yes('切换会重启服务，继续？'):raise Cancel()
        s['selected']=n
    elif k=='2':
        if n==s['selected'] and active() and not yes('更改当前节点将重启服务，继续？'):raise Cancel()
        s['nodes'][n]=node_input()
    elif k=='3':
        name=new_alias(s['nodes'])
        s['nodes']={name if key==n else key:v for key,v in s['nodes'].items()}
        if n==s['selected']:s['selected']=name
    else:
        req(n!=s['selected'] or not active(),'请先切换节点或停止服务。')
        confirm_word(f'从当前配置删除 {n}，历史与快照可能仍保留凭据','DELETE')
        del s['nodes'][n]
        if s['selected']==n:s['selected']=next(iter(s['nodes']),None)
    commit_nodes(before,s)
    note('ok','已保存。当前节点 '+(s['selected'] or '无'))

def pick_port(old,live=False):
    def validate(v):
        p=port(v)
        if p!=old or not live:socket_free(p)
        return p
    return field(f'Mixed 端口 1024–65535，回车使用 {old}，0 返回：',validate,str(old))

def port_menu():
    s=local_state()
    live=active()
    p=pick_port(s['port'],live)
    if p==s['port']:return
    if live and not yes('修改端口将重启服务，继续？'):raise Cancel()
    commit_nodes(s,dict(s,port=p))
    note('ok',f'监听地址已设为 127.0.0.1:{p}，请同步修改应用设置。')

def parse_bundle(raw):
    # Accept only lines of already supported share links or a single Base64 wrapper.
    req(0<len(raw)<=1024*1024,'订阅文件为空或超过 1 MiB。')
    raw=raw.strip()
    if not raw.startswith((b'vless://',b'vmess://')):
        try:
            block=b''.join(raw.split())
            raw=base64.b64decode(block+b'='*(-len(block)%4),altchars=b'-_',validate=True)
        except ValueError:raise ValueError('订阅格式应为多行分享链接或其 Base64 编码。') from None
    try:lines=[v.strip() for v in raw.decode('utf-8').splitlines() if v.strip()]
    except UnicodeError:raise ValueError('订阅文件必须采用 UTF-8 编码。') from None
    req(0<len(lines)<=64,'每次可导入 1–64 个节点。')
    result=[]
    for i,line in enumerate(lines,1):
        try:result.append(parse_link(line))
        except _NodeError as exc:raise ValueError(f'第 {i} 个节点无效，未导入。{exc}') from None
    return result

def import_bundle():
    before=local_state()
    print('从本机导入多行 VLESS / VMess 分享链接或 Base64 订阅文件。')
    print('文件应为 root 所有、权限 600。使用相同前缀可按编号更新已有节点。')
    path=Path(ask('文件绝对路径（隐藏）：',True))
    req(path.is_absolute(),'请指定绝对路径。')
    trusted(path)
    req(not path.stat().st_mode&0o077,'请将订阅文件权限设置为 600。')
    with path.open('rb') as f:items=parse_bundle(f.read(1024*1024+1))
    prefix=label(ask('节点前缀（最多 17 个字符）：'))
    req(len(prefix)<=17,'前缀过长。')
    incoming={f'{prefix}-{i:02d}':n for i,n in enumerate(items,1)}
    s=copy.deepcopy(before)
    duplicates=set(incoming)&set(s['nodes'])
    s['nodes'].update(incoming)
    req(len(s['nodes'])<=64,'导入后超过 64 个节点，未保存。')
    if not s['selected']:s['selected']=next(iter(incoming))
    print(f'共 {len(items)} 个节点，按文件顺序命名。未列出的已有节点不会被删除。')
    if duplicates:print('将覆盖同名节点：',', '.join(sorted(duplicates)))
    if render(before)!=render(s) and active():note('warn','当前节点配置将改变，服务会重启。')
    confirm_word('确认本次导入','IMPORT')
    commit_nodes(before,s)
    note('ok','已导入。原始文件仍由你保管。')

def bulk_remove():
    before=local_state()
    names=list(before['nodes'])
    req(names,'暂无节点。')
    for i,n in enumerate(names,1):print(i,n,'[当前]' if n==before['selected'] else '')
    ids=ask('待删除的节点编号（以逗号分隔）：').split(',')
    chosen={names[_n_num(v.strip(),1,len(names),'无效编号。')-1] for v in ids}
    req(before['selected'] not in chosen or not active(),'请先切换或停止当前节点。')
    print('即将删除',', '.join(sorted(chosen)))
    confirm_word('从当前配置中删除，历史和快照可能仍保留凭据','DELETE')
    s=copy.deepcopy(before)
    s['nodes']={k:v for k,v in s['nodes'].items() if k not in chosen}
    if s['selected'] in chosen:s['selected']=next(iter(s['nodes']),None)
    commit_nodes(before,s)
    note('ok','已保存节点列表。')


def preflight():
    osinfo=Path('/etc/os-release').read_text().splitlines()
    name=next((line.split('=',1)[1].strip('"') for line in osinfo if line.startswith('PRETTY_NAME=')),'Linux')
    print(f"{name} · {os.uname().machine} · Python {sys.version.split()[0]}")
    print('权限', 'root' if os.geteuid()==0 else '需 sudo', ' / systemd',
          '可用' if Path('/run/systemd/system').is_dir() else '未发现')
    missing=missing_packages()
    if missing:note('warn','缺少依赖，建议 sudo apt-get install '+' '.join(missing))
    else:note('ok','安装工具齐全。')
    if shutil.which('dpkg'):note('ok','软件包架构 '+_sb_arch())
    if not os.path.lexists(A):
        try:socket_free(10808)
        except ValueError as e:note('warn',str(e))
        else:note('ok','默认端口 10808 当前可用。')
    if not missing and Path('/run/systemd/system').is_dir():
        conflicts()
        note('ok','未检测到脚本所列的代理服务冲突。')
    print('网络与签名在下载时校验。TUN 需要可用的独立控制台及 SSH_CONNECTION。')
    return missing

def service_action(action):
    with lock():
        service(action)
        enabled=ctl('is-enabled',UNIT.name,check=False).stdout.strip()
        live=active()
    messages={'start':'本地监听已就绪','restart':'已重启并验证本地监听','stop':'服务已停止',
              'enable':'已开启开机自启','disable':'已关闭开机自启'}
    note('ok',messages[action]+f"。当前{'运行中' if live else '未运行'}，自启 {enabled}。")
    if action in ('start','restart'):
        print('本地监听通过，远端连通性请用代理测试确认。')
        usage(readstate())

def setup():
    print('[1/5] 检查 Debian / Ubuntu 环境，安装目标 '+str(A))
    missing=preflight()
    if missing:
        print('以下操作会修改系统软件包，仅在确认后执行。')
        if not yes('通过 apt-get 安装以上缺失依赖？'):raise Cancel()
        r=subprocess.run(['/usr/bin/apt-get','install',*missing])
        req(not r.returncode,'安装依赖未完成，请检查 apt 源和系统包状态。')
        verify_tools()
    p=pick_port(10808)
    print(f'将安装独立核心、管理器与 systemd 单元，仅监听 127.0.0.1:{p}。不会启用 TUN。')
    if not yes('继续安装？'):raise Cancel()
    with lock():install(p)
    print('再次管理  sudo '+MANAGER)
    if not yes('[4/5] 立即添加节点？',True):return
    add_nodes()
    if yes('[5/5] 启动并验证本地监听？',True):service_action('start')
    if yes('开启开机自启？'):service_action('enable')
    if active() and yes('通过代理请求 https://example.com/ 进行测试？'):proxy_test()
    note('ok','向导完成，可随时从主菜单修改。')

def updates():
    local_state()
    m=checked_meta()
    print(f"核心 {m['version']}，管理器 {m.get('manager_version','旧版')}，当前运行脚本 {VERSION}")
    print('核心仅更新至兼容的 1.14.x。管理器从当前运行的本地脚本更新。')
    k=choose('1 更新核心 / 2 更新管理器 / 3 回退核心 / 4 环境检查','1234')
    if k=='4':preflight();return
    if k=='2':
        if digest(Path(__file__))==m['manager']:
            print('管理器与当前脚本一致。升级时请用 sudo bash 运行可信新版脚本。')
            return
        confirm_word('使用当前脚本替换已安装管理器','UPDATE')
        with lock():update_manager()
    else:
        if k=='3':confirm_word('切换到上一核心，运行中的服务将重启','ROLLBACK')
        elif not yes('下载并验证官方核心，有更新时将重启运行中的服务，继续？'):return
        with lock():change_core(k=='3')

def tun_menu():
    s=readstate()
    if s['mode']!='local':
        if yes('切回本地代理并重启运行中的服务？'):recover()
        return
    print('当前为本地应用代理。TUN 仅适用于有带外控制台的专用客户端主机。')
    m=choose('2 TUN 指定网段 / 3 TUN 全局','23')
    req(active() and s['selected'],'请先添加节点并启动服务。')
    req(ssh_session(),'无法验证 SSH。请用 sudo --preserve-env=SSH_CONNECTION '+MANAGER+' 登录管理。')
    lst=field('分流 CIDR，以逗号分隔：',cidrs) if m=='2' else []
    note('warn','TUN 改变本机路由，可能导致 SSH 断开。公网入站业务、容器、网关和多网卡策略主机请勿启用。')
    print('管理连接、局域网、节点及已识别的 DNS 等会排除。仅本次开机有效。')
    print('需要在 120 秒内从同一来源 IP 新建不复用的 SSH 连接确认，否则回退。')
    print('紧急回退  sudo '+MANAGER+' --local')
    confirm_word('已验证云厂商串行或 VNC 控制台可登录','CONSOLE')
    key=proxy_test(ask('先经代理验证 HTTPS 地址 [https://example.com/]：') or 'https://example.com/')
    expiry=time.monotonic()+90
    confirm_word('开始 TUN 试用','ENABLE TUN')
    with lock():
        req(time.monotonic()<expiry,'测试已过期，请重新验证。')
        change_tun('split' if m=='2' else 'global',lst,key)

def recover():
    with lock():
        owned_service()
        rollback()
    note('ok','已恢复本地模式。')

def logs():
    owned_service()
    r=run('journalctl','--no-pager','--output=short-iso','-n','25','-u',UNIT.name,'_PID=1')
    print('仅显示 systemd 生命周期记录。核心访问日志已禁用。')
    print(r.stdout.strip() or '暂无记录。')

def remove_menu():
    no_pending()
    old=current()
    print(f"将删除专属核心、服务、管理器、{len(readstate()['nodes'])} 个节点及 {len(history())} 个配置版本（含快照）。")
    confirm_word('卸载后无法恢复','UNINSTALL')
    with lock():
        req(current()==old,'配置已经变更，请重新确认。')
        uninstall()
    raise Leave()


FAILURES=(ValueError,RuntimeError,OSError,subprocess.SubprocessError,KeyError,TypeError,IndexError,AttributeError,OverflowError)

def error(exc):
    if isinstance(exc,(UnicodeError,json.JSONDecodeError,KeyError,TypeError,IndexError,AttributeError,OverflowError)):
        note('bad','状态文件或外部命令数据格式异常，请检查配置与系统版本。')
    elif isinstance(exc,FileNotFoundError):note('bad','缺少必要文件，请检查安装目录、服务单元与系统依赖。')
    elif isinstance(exc,PermissionError):note('bad','权限不足，请检查 sudo 和文件权限。')
    elif isinstance(exc,(OSError,subprocess.SubprocessError)):note('bad','系统操作失败，请检查服务、磁盘、依赖和权限。')
    else:note('bad',str(exc))

def status():
    owned_service()
    s=effective(readstate())
    meta=json.loads(safeget(A/'meta'))
    state=ctl('is-active',UNIT.name,check=False).stdout.strip()
    enabled=ctl('is-enabled',UNIT.name,check=False).stdout.strip()
    r=pending()
    if r and r['boot']!=boot():r=None
    return dict(s=s,v=meta['version'],mgr=meta.get('manager_version','旧版'),state=state,
                enabled=enabled,health=last_test(),trial=r)

def panel(data=None,options=True):
    w=cols()
    rule='+'+'-'*(w-2)+'+'
    def line(t,k='txt'):
        if w<35:
            print(paint(t,k))
            return
        x=clip(t,w-4)
        print('| '+paint(x,k)+' '*(w-3-width(x))+'|')
    print(paint(rule,'accent'))
    line('DZ / SING-BOX   ·   Linux SSH   v'+VERSION,'accent')
    if not data:
        line('未安装   ·   本机应用代理优先','warn')
        if options:
            print(rule)
            for t in ('1  安装客户端','2  环境检查','3  使用说明','0  退出'):line(t)
        print(rule)
        return
    s=data['s']
    ev=data['state']
    enabled={'enabled':'已开启','disabled':'已关闭'}.get(data['enabled'],data['enabled'] or '未知')
    service_text={'active':'运行中','inactive':'已停止','failed':'启动失败','activating':'启动中','deactivating':'停止中'}.get(ev,ev or '未知')
    line(f"核心 {data['v']}    已安装管理器 {data['mgr']}")
    line(f'服务 {service_text}    开机自启 {enabled}','ok' if ev=='active' else ('bad' if ev=='failed' else 'warn'))
    line('配置模式  '+{'local':'本地应用代理','split':'TUN 指定网段','global':'TUN 全局'}[s['mode']])
    line(f"节点 {s['selected'] or '未选中'}  /  共 {len(s['nodes'])} 个")
    if s['selected']:line('协议 '+protocol(s['nodes'][s['selected']]))
    line(f"HTTP / SOCKS5   127.0.0.1:{s['port']}")
    msg,key=data['health']
    line('最近测试  '+msg,key)
    print(rule)
    if data['trial']:
        r=data['trial']
        left=max(0,int(r['deadline']-time.monotonic())) if r['boot']==boot() else 0
        line(f'TUN 等待独立 SSH 确认，剩余约 {left} 秒','warn')
        print('请关闭 SSH 连接复用，新建同一来源 IP 的连接执行')
        print('sudo --preserve-env=SSH_CONNECTION '+MANAGER+' --confirm')
        if options:line('1 刷新   2 立即回退   0 退出（定时器继续）')
    elif options:
        rows=[('1  安装与更新','2  添加节点'),
              ('3  节点管理 / 切换','4  本地代理端口'),
              ('5  代理模式 / TUN','6  服务 / 开机自启'),
              ('7  代理测试与诊断','8  服务日志'),
              ('10 配置快照与恢复','11 使用说明'),
              ('12 订阅文件 / 批量操作','')]
        for left,right in rows:
            if w>=52:
                line(left+' '*(26-width(left))+right)
            else:
                line(left)
                if right:line(right)
        line('9  卸载客户端','warn')
        line('0  退出')
    print(rule)

def dispatch(k,data):
    if not data:
        if k=='1':setup()
        elif k=='2':preflight()
        elif k=='3':usage(empty())
        else:note('warn','请先选择 1 安装客户端。')
        return
    if data['trial']:
        if k=='2':recover()
        return
    if k=='12':
        local_state()
        if choose('1 本地订阅文件 / 2 批量删除','12')=='1':import_bundle()
        else:bulk_remove()
        return
    if k=='6':
        a=choose('1 启动 / 2 停止 / 3 重启 / 4 开机自启 / 5 取消自启','12345')
        service_action({'1':'start','2':'stop','3':'restart','4':'enable','5':'disable'}[a])
        return
    actions={'1':updates,'2':add_nodes,'3':nodes_menu,'4':port_menu,'5':tun_menu,
             '7':test_menu,'8':logs,'9':remove_menu,'10':backups,'11':lambda:usage(data['s'])}
    req(k in actions,'请输入菜单上的数字。')
    actions[k]()

def recovery_menu():
    print('未能正常读取安装状态。保留原文件，请检查 '+str(A)+' 与 '+str(UNIT))
    k=input('1 重试 / 2 环境检查 / 3 系统服务日志 / 4 紧急回退 / 0 退出 > ').strip()
    if k=='0':raise Leave()
    if k=='2':preflight()
    if k=='3':logs()
    if k=='4':recover()
    return k=='1'

def interactive():
    import select as io_select
    while True:
        try:
            if sys.stdout.isatty() and os.environ.get('TERM','dumb')!='dumb':
                print('\033[2J\033[H',end='')
            try:
                data=None
                if os.path.lexists(A):
                    owned()
                    r=pending()
                    stale=(r and (r['boot']!=boot() or time.monotonic()>=r['deadline']))
                    configured=readstate()
                    if stale or (not r and configured['mode']!='local' and configured.get('boot')!=boot()):
                        with lock():
                            owned_service()
                            reconcile()
                    data=status()
                panel(data)
            except FAILURES as exc:
                error(exc)
                if recovery_menu():continue
            else:
                if data and data['trial']:
                    print('选择 > ',end='',flush=True)
                    if not io_select.select([sys.stdin],[],[],1)[0]:continue
                    k=input().strip()
                else:k=input('选择 > ').strip()
                if k=='0':return
                if not k:continue
                try:dispatch(k,data)
                except (KeyboardInterrupt,Cancel):
                    note('warn','操作中断，请核对当前状态。')
                if (data and data['trial']) or (A/'pending').exists():continue
        except FAILURES as exc:error(exc)
        except Cancel:continue
        try:input('\n按回车返回菜单…')
        except KeyboardInterrupt:pass

def main():
    os.environ['PATH']='/usr/sbin:/usr/bin:/sbin:/bin'
    os.umask(0o077)
    os.environ['LC_ALL']='C'
    args=sys.argv[1:]
    if args==['--version']:
        print(VERSION)
        return
    if args==['--preview']:
        s=empty()
        s.update(selected='示例节点',nodes={'示例节点':{'type':'vless','tls':{'enabled':True}}})
        panel(dict(s=s,v='1.14.x (示例)',mgr=VERSION,state='active',enabled='disabled',health=('未测试','dim'),trial=None))
        return
    if args in (['--help'],['-h']):
        print(f"""Debian / Ubuntu · systemd · amd64 / arm64 · Python 3.9+
首次安装或从本地新版脚本升级管理器   sudo bash dz-singbox.sh
交互管理   sudo {MANAGER}
SSH 下使用 TUN   sudo --preserve-env=SSH_CONNECTION {MANAGER}
免安装   --preview  --version  --help  --check
管理     --status  --start  --stop  --restart  --enable  --disable
测试     --test（经本地 SOCKS5 请求 https://example.com/）
回退     --local    新 SSH 确认试用   --confirm
菜单输入 0 返回。节点资料仅接受交互终端输入。""")
        return
    if args==['--serve']:serve();return
    if args==['--check']:
        missing=preflight()
        req(not missing and sys.version_info>=(3,9) and Path('/run/systemd/system').is_dir(),'安装条件未满足。')
        return
    if not args:req(sys.stdin.isatty(),'请从交互终端运行。无人值守查询请使用 --status。')
    deps()
    if not args:interactive();return
    if len(args)==2 and args[0]=='--rollback' and re.fullmatch('[0-9a-f]{16}',args[1]):
        with lock():rollback(args[1])
        return
    req(len(args)==1,'无效参数，见 --help。')
    if not os.path.lexists(A):
        if args==['--status']:panel(None,False)
        raise ValueError('未安装，请先执行 sudo bash dz-singbox.sh。')
    cmd=args[0]
    if cmd=='--status':panel(status(),False)
    elif cmd=='--local':recover()
    elif cmd=='--confirm':
        with lock():confirm()
    elif cmd=='--test':proxy_test()
    elif cmd in ('--start','--stop','--restart','--enable','--disable'):
        with lock():
            owned_service()
            reconcile()
        service_action(cmd[2:])
    else:raise ValueError('无效参数，见 --help。')

if __name__=='__main__':
    try:main()
    except Leave:pass
    except EOFError:print('\n已退出。')
    except KeyboardInterrupt:
        print('\n已中断，请核对当前状态。')
        sys.exit(130)
    except FAILURES as exc:
        error(exc)
        sys.exit(1)

