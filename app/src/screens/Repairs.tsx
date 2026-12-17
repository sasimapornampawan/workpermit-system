import { useState, type FormEvent } from 'react';
import { Button, Field, FormMessage, Select, TextArea, TextInput } from '../components/form';
import { Card, CardTitle, DataState, Pill, TableHead, TableRow, ellipsis } from '../components/ui';
import { useCan } from '../hooks/useAuth';
import { notifyDataChanged, usePermits, useRepairEvents, useRepairs } from '../hooks/useData';
import { supabase, type RepairRequest, type RepairStatus } from '../lib/supabase';
import { C, L, MONO, type Tone } from '../theme';

const STATUS: Record<RepairStatus, { label: string; tone: Tone }> = {
  new: { label: 'แจ้งใหม่', tone: 'info' },
  in_progress: { label: 'กำลังซ่อม', tone: 'warn' },
  waiting_permit: { label: 'รอใบ Permit', tone: 'warn' },
  done: { label: 'เสร็จแล้ว', tone: 'ok' },
  cancelled: { label: 'ยกเลิก', tone: 'flat' },
};
const CLOSED: RepairStatus[] = ['done', 'cancelled'];
/** Permits that can still be linked to a repair (closed or rejected ones are not offered). */
const PERMIT_OPEN = ['pending', 'approved', 'active', 'suspended'];

const COLS = '116px minmax(0, 1.4fr) minmax(0, 1fr) 64px 124px 110px';
const FILTERS = [['open', 'ยังไม่ปิด'], ['closed', 'ปิดแล้ว'], ['all', 'ทั้งหมด']] as const;
type Filter = (typeof FILTERS)[number][0];

const formatDateTime = (iso: string) => new Date(iso).toLocaleString('th-TH', { dateStyle: 'medium', timeStyle: 'short' });
const chip = (on: boolean) => ({
  fontSize: 12, padding: '5px 11px', borderRadius: 6, cursor: 'pointer',
  border: `1px solid ${on ? C.accBd : L.idle}`, background: on ? C.accBg : '#fff',
});

export function Repairs() {
  const can = useCan();
  const repairs = useRepairs();
  const [filter, setFilter] = useState<Filter>('open');
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const canRequest = can('request_repairs');

  const rows = repairs.data
    .filter((r) => (filter === 'open' ? !CLOSED.includes(r.status) : filter === 'closed' ? CLOSED.includes(r.status) : true))
    .sort((a, b) => Number(b.priority === 'ด่วน') - Number(a.priority === 'ด่วน') || b.requested_at.localeCompare(a.requested_at));
  const selected = repairs.data.find((r) => r.id === selectedId);

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      {canRequest && <RepairForm />}

      <Card style={{ overflowX: 'auto' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '13px 18px', borderBottom: `1px solid ${L.headBd}`, flexWrap: 'wrap' }}>
          <CardTitle title="รายการแจ้งซ่อม" sub="คลิกรายการเพื่อดูประวัติและอัปเดตสถานะ" style={{ flex: 1 }} />
          {FILTERS.map(([value, label]) => (
            <div key={value} onClick={() => setFilter(value)} style={chip(filter === value)}>{label}</div>
          ))}
        </div>
        <TableHead columns={COLS} minWidth={800} labels={['เลขที่', 'อุปกรณ์ / อาการ', 'พื้นที่ / หน่วยงาน', 'ด่วน', 'สถานะ', 'วันที่แจ้ง']} />
        <DataState loading={repairs.loading} error={repairs.error} count={rows.length} empty="ยังไม่มีรายการแจ้งซ่อม" />
        {rows.map((r) => {
          const s = STATUS[r.status];
          return (
            <TableRow
              key={r.id}
              columns={COLS}
              minWidth={800}
              onClick={() => setSelectedId(r.id)}
              style={{ background: selectedId === r.id ? C.accBg : undefined }}
            >
              <div style={{ fontFamily: MONO, fontSize: 12 }}>{r.request_no}</div>
              <div style={{ minWidth: 0 }}>
                <div style={{ fontSize: 12.5, fontWeight: 500, ...ellipsis }}>
                  {r.equipment_no}{r.equipment_name ? ` · ${r.equipment_name}` : ''}
                </div>
                <div style={{ fontSize: 11.5, color: 'oklch(0.5 0.02 265)', ...ellipsis }}>{r.problem}</div>
              </div>
              <div style={{ minWidth: 0 }}>
                <div style={{ fontSize: 12, ...ellipsis }}>{r.area}</div>
                <div style={{ fontSize: 11.5, color: 'oklch(0.5 0.02 265)', ...ellipsis }}>{r.requester_dept}</div>
              </div>
              <div>{r.priority === 'ด่วน' && <Pill t="bad">ด่วน</Pill>}</div>
              <div><Pill t={s.tone}>{s.label}</Pill></div>
              <div style={{ fontSize: 11.5, color: 'oklch(0.45 0.02 265)' }}>{formatDateTime(r.requested_at)}</div>
            </TableRow>
          );
        })}
      </Card>

      {selected && <RepairDetail key={selected.id} repair={selected} canManage={can('manage_repairs')} onClose={() => setSelectedId(null)} />}
    </div>
  );
}

function RepairForm() {
  const [equipmentNo, setEquipmentNo] = useState('');
  const [equipmentName, setEquipmentName] = useState('');
  const [area, setArea] = useState('');
  const [dept, setDept] = useState('');
  const [priority, setPriority] = useState<'ปกติ' | 'ด่วน'>('ปกติ');
  const [problem, setProblem] = useState('');
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState<{ error: boolean; text: string } | null>(null);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!supabase) return;
    const missing = [
      !equipmentNo.trim() && 'เลขอุปกรณ์',
      !area.trim() && 'พื้นที่',
      !dept.trim() && 'หน่วยงานผู้แจ้ง',
      !problem.trim() && 'อาการเสีย',
    ].filter((m): m is string => !!m);
    if (missing.length) {
      setMessage({ error: true, text: `กรุณากรอก ${missing.join(', ')}` });
      return;
    }
    setSaving(true);
    setMessage(null);
    const { data, error } = await supabase
      .from('repair_requests')
      .insert({
        equipment_no: equipmentNo.trim(),
        equipment_name: equipmentName.trim() || null,
        area: area.trim(),
        requester_dept: dept.trim(),
        priority,
        problem: problem.trim(),
      })
      .select('request_no')
      .single();
    setSaving(false);
    if (error) {
      setMessage({ error: true, text: `บันทึกไม่สำเร็จ: ${error.message}` });
      return;
    }
    setEquipmentNo('');
    setEquipmentName('');
    setArea('');
    setProblem('');
    setPriority('ปกติ');
    setMessage({ error: false, text: `แจ้งซ่อมแล้ว — เลขที่ ${data.request_no}` });
    notifyDataChanged();
  }

  return (
    <Card style={{ padding: 18 }}>
      <form onSubmit={submit}>
        <div style={{ fontSize: 14, fontWeight: 600, marginBottom: 14 }}>แจ้งซ่อมใหม่</div>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 14 }}>
          <Field label="เลขอุปกรณ์ (ตามทะเบียน)"><TextInput value={equipmentNo} onChange={(e) => setEquipmentNo(e.target.value)} placeholder="เช่น P-1203" /></Field>
          <Field label="ชื่ออุปกรณ์"><TextInput value={equipmentName} onChange={(e) => setEquipmentName(e.target.value)} placeholder="เช่น ปั๊มน้ำหล่อเย็น" /></Field>
          <Field label="พื้นที่ปฏิบัติงาน"><TextInput value={area} onChange={(e) => setArea(e.target.value)} placeholder="เช่น หน่วยผลิต A — ชั้น 2" /></Field>
          <Field label="หน่วยงานผู้แจ้ง"><TextInput value={dept} onChange={(e) => setDept(e.target.value)} placeholder="เช่น ฝ่ายผลิต 2" /></Field>
          <Field label="ความเร่งด่วน">
            <Select value={priority} onChange={(e) => setPriority(e.target.value as 'ปกติ' | 'ด่วน')}>
              <option value="ปกติ">ปกติ</option>
              <option value="ด่วน">ด่วน</option>
            </Select>
          </Field>
          <Field label="อาการเสีย / งานที่ต้องซ่อม" wide><TextArea rows={3} value={problem} onChange={(e) => setProblem(e.target.value)} /></Field>
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginTop: 14, flexWrap: 'wrap' }}>
          <Button type="submit" disabled={saving}>{saving ? 'กำลังบันทึก...' : 'แจ้งซ่อม'}</Button>
          {message && <FormMessage error={message.error}>{message.text}</FormMessage>}
        </div>
      </form>
    </Card>
  );
}

function RepairDetail({ repair, canManage, onClose }: { repair: RepairRequest; canManage: boolean; onClose: () => void }) {
  const events = useRepairEvents();
  const permits = usePermits();
  const [note, setNote] = useState('');
  const [permitId, setPermitId] = useState(repair.permit_id ?? '');
  const [busy, setBusy] = useState<RepairStatus | null>(null);
  const [message, setMessage] = useState<{ error: boolean; text: string } | null>(null);

  const closed = CLOSED.includes(repair.status);
  const status = STATUS[repair.status];
  const linkedPermit = permits.data.find((p) => p.id === repair.permit_id);
  const permitOptions = permits.data.filter((p) => PERMIT_OPEN.includes(p.status) || p.id === repair.permit_id);
  const history = events.data
    .filter((e) => e.repair_id === repair.id)
    .sort((a, b) => a.acted_at.localeCompare(b.acted_at));

  async function update(next: RepairStatus) {
    if (!supabase) return;
    if ((next === 'done' || next === 'cancelled') && !note.trim()) {
      setMessage({ error: true, text: next === 'done' ? 'กรุณาระบุผลการซ่อม' : 'กรุณาระบุเหตุผลที่ยกเลิก' });
      return;
    }
    setBusy(next);
    setMessage(null);
    const { error } = await supabase.rpc('set_repair_status', {
      p_repair_id: repair.id,
      p_status: next,
      p_note: note.trim() || null,
      p_permit_id: permitId || null,
    });
    setBusy(null);
    if (error) {
      setMessage({ error: true, text: `ดำเนินการไม่สำเร็จ: ${error.message}` });
      return;
    }
    setNote('');
    setMessage({ error: false, text: `อัปเดตเป็น "${STATUS[next].label}" แล้ว` });
    notifyDataChanged();
  }

  return (
    <Card style={{ padding: 18 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 14, flexWrap: 'wrap' }}>
        <div style={{ fontFamily: MONO, fontSize: 15, fontWeight: 600, color: 'oklch(0.4 0.1 265)' }}>{repair.request_no}</div>
        <Pill t={status.tone}>{status.label}</Pill>
        {repair.priority === 'ด่วน' && <Pill t="bad">ด่วน</Pill>}
        <div style={{ flex: 1 }} />
        <Button variant="outline" onClick={onClose} style={{ padding: '5px 11px', fontSize: 12 }}>ปิดหน้าต่าง</Button>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 20, alignItems: 'start' }}>
        <div>
          <div style={{ display: 'grid', gridTemplateColumns: '130px minmax(0, 1fr)', gap: '8px 12px', fontSize: 12.5 }}>
            {([
              ['อุปกรณ์', `${repair.equipment_no}${repair.equipment_name ? ` · ${repair.equipment_name}` : ''}`],
              ['พื้นที่', repair.area],
              ['หน่วยงานผู้แจ้ง', repair.requester_dept],
              ['แจ้งเมื่อ', formatDateTime(repair.requested_at)],
              ['Work Permit', linkedPermit ? linkedPermit.permit_no : '—'],
              ['ผลการปิดงาน', repair.close_note || '—'],
            ] as [string, string][]).map(([label, value]) => (
              <div key={label} style={{ display: 'contents' }}>
                <div style={{ color: 'oklch(0.52 0.02 265)' }}>{label}</div>
                <div>{value}</div>
              </div>
            ))}
          </div>
          <div style={{ marginTop: 12, padding: '10px 12px', borderRadius: 8, background: 'oklch(0.985 0.004 265)', border: `1px solid ${L.headBd}`, fontSize: 12.5, lineHeight: 1.55, whiteSpace: 'pre-wrap' }}>
            {repair.problem}
          </div>

          {canManage && !closed && (
            <div style={{ marginTop: 16, paddingTop: 14, borderTop: `1px solid ${L.headBd}` }}>
              <div style={{ fontSize: 13, fontWeight: 600, marginBottom: 8 }}>อัปเดตงานซ่อม</div>
              <Field label="เชื่อมกับ Work Permit (ถ้ามี)">
                <Select value={permitId} onChange={(e) => setPermitId(e.target.value)}>
                  <option value="">— ยังไม่มี —</option>
                  {permitOptions.map((p) => (
                    <option key={p.id} value={p.id}>{p.permit_no} · {p.area}</option>
                  ))}
                </Select>
              </Field>
              <div style={{ marginTop: 10 }}>
                <TextArea rows={2} value={note} onChange={(e) => setNote(e.target.value)} placeholder="หมายเหตุ (จำเป็นเมื่อปิดงานหรือยกเลิก)" />
              </div>
              <div style={{ display: 'flex', gap: 8, marginTop: 10, flexWrap: 'wrap' }}>
                {repair.status !== 'in_progress' && (
                  <Button variant="outline" disabled={busy !== null} onClick={() => update('in_progress')}>
                    {busy === 'in_progress' ? 'กำลังบันทึก...' : 'รับงาน / กำลังซ่อม'}
                  </Button>
                )}
                {repair.status !== 'waiting_permit' && (
                  <Button variant="outline" disabled={busy !== null} onClick={() => update('waiting_permit')}>
                    {busy === 'waiting_permit' ? 'กำลังบันทึก...' : 'รอใบ Permit'}
                  </Button>
                )}
                <Button disabled={busy !== null} onClick={() => update('done')}>
                  {busy === 'done' ? 'กำลังบันทึก...' : 'งานเสร็จ'}
                </Button>
                <Button variant="outline" disabled={busy !== null} onClick={() => update('cancelled')} style={{ color: C.red }}>
                  {busy === 'cancelled' ? 'กำลังบันทึก...' : 'ยกเลิกใบนี้'}
                </Button>
              </div>
              {message && <FormMessage error={message.error} style={{ marginTop: 10 }}>{message.text}</FormMessage>}
            </div>
          )}
          {!canManage && message && <FormMessage error={message.error} style={{ marginTop: 10 }}>{message.text}</FormMessage>}
        </div>

        <div>
          <div style={{ fontSize: 13, fontWeight: 600, marginBottom: 10 }}>ประวัติ</div>
          <DataState loading={events.loading} error={events.error} count={history.length} style={{ padding: 0 }} />
          {history.map((h) => (
            <div key={h.id} style={{ paddingBottom: 12 }}>
              <div style={{ fontSize: 12.5, fontWeight: 500 }}>
                {STATUS[h.status].label}{h.profiles?.full_name ? ` — ${h.profiles.full_name}` : ''}
              </div>
              <div style={{ fontFamily: MONO, fontSize: 10.5, color: C.mut }}>{formatDateTime(h.acted_at)}</div>
              {h.note && <div style={{ fontSize: 12, color: 'oklch(0.45 0.02 265)', marginTop: 2 }}>{h.note}</div>}
            </div>
          ))}
        </div>
      </div>
    </Card>
  );
}
