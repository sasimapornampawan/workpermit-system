import type { CSSProperties } from 'react';
import { BRAND } from '../brand';
import { PERMIT_TYPES } from '../data';
import { ROLE_LABEL, type Permit, type PermitApproval, type Role } from '../lib/supabase';
import { SANS } from '../theme';

/** Layout of FP-MT-01-72 Work Permit. Print-only: shown through body[data-print="permit"]. */
export const PERMIT_FORM_CODE = 'FP-MT-01-72 Work Permit Rev.00';

/** Section 4 items from the paper form. The system does not store these, so they print as blank boxes to tick by hand. */
const SPECIAL_CONDITIONS = [
  'ผ่านการ Safety Induction',
  'ต้องมีผู้คุมงานตลอดเวลา',
  'ตรวจสอบพื้นที่ก่อนเริ่มงาน',
  'ต้องใช้ระบบ LOTO',
  'ต้องมีผู้เฝ้าระวังก๊าซ',
  'ทดสอบบรรยากาศก่อนเข้า',
  'ติดตั้งป้ายเตือนและกั้นเขต',
  'แจ้ง อปก./ดับเพลิงล่วงหน้า',
];

const fmt = (iso: string | null) => (iso ? new Date(iso).toLocaleString('th-TH', { dateStyle: 'medium', timeStyle: 'short' }) : '—');
const box = (on: boolean) => (on ? '☑' : '☐');

const cell: CSSProperties = { border: '1px solid #444', padding: '4px 7px', verticalAlign: 'top', fontSize: 11.5, lineHeight: 1.45 };
const label: CSSProperties = { ...cell, width: '24%', background: '#f1f3f7', fontWeight: 600 };
const head: CSSProperties = { ...cell, background: '#0B2259', color: '#fff', fontWeight: 600, fontSize: 12 };
const blank: CSSProperties = { borderBottom: '1px dotted #666', height: 18 };

export function PermitForm({ permit, approvals }: { permit: Permit; approvals: PermitApproval[] }) {
  const selectedCodes = permit.work_types?.length
    ? permit.work_types
    : PERMIT_TYPES.filter((t) => permit.type.includes(t.name)).map((t) => t.code);
  const separator = permit.type.indexOf(' — ');
  const jobTitle = separator >= 0 ? permit.type.slice(separator + 3) : permit.type;
  const ppe = permit.ppe ?? [];

  // Latest approved decision per step; step 3 only applies to high-risk work.
  const steps: Role[] = ['safety', 'area_owner', ...(permit.risk === 'สูง' ? ['manager' as const] : [])];
  const approvedBy = (step: Role) => {
    const found = approvals
      .filter((a) => a.permit_id === permit.id && a.step === step && a.decision === 'approved')
      .sort((a, b) => b.decided_at.localeCompare(a.decided_at))[0];
    return found ? { name: found.profiles?.full_name ?? '', at: found.decided_at } : null;
  };

  return (
    <div style={{ fontFamily: SANS, color: '#000', width: '100%' }}>
      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed' }}>
        <tbody>
          <tr>
            <td style={{ ...cell, width: '22%', textAlign: 'center' }}>
              <img src={BRAND.logo} alt="" style={{ height: 40 }} />
              <div style={{ fontSize: 9.5, marginTop: 2 }}>{BRAND.nameTh}</div>
            </td>
            <td style={{ ...cell, textAlign: 'center', fontSize: 15, fontWeight: 700 }}>
              ใบอนุญาตทำงาน (Work Permit)
              <div style={{ fontSize: 10.5, fontWeight: 400 }}>ใบอนุญาตมีผล 12 ชั่วโมง นับจากเวลาอนุมัติ</div>
            </td>
            <td style={{ ...cell, width: '26%', fontSize: 10.5 }}>
              <div>{PERMIT_FORM_CODE}</div>
              <div style={{ fontWeight: 700, fontSize: 12.5, marginTop: 3 }}>เลขที่ {permit.permit_no}</div>
            </td>
          </tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td colSpan={2} style={head}>1. ประเภทงาน</td></tr>
          <tr>
            <td colSpan={2} style={cell}>
              <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '3px 14px' }}>
                {PERMIT_TYPES.map((t) => (
                  <div key={t.code}>{box(selectedCodes.includes(t.code))} {t.name} ({t.code})</div>
                ))}
                <div>{box(false)} อื่น ๆ ............................................</div>
              </div>
            </td>
          </tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td colSpan={4} style={head}>2. ข้อมูลงานและผู้ขออนุญาต</td></tr>
          <tr>
            <td style={label}>ชื่องาน</td><td style={cell} colSpan={3}>{jobTitle}</td>
          </tr>
          <tr>
            <td style={label}>ผู้รับเหมา</td><td style={cell}>{permit.contractors?.name ?? '—'}</td>
            <td style={label}>หน่วยงานผู้ขอ</td><td style={cell}>{permit.requester_dept || '—'}</td>
          </tr>
          <tr>
            <td style={label}>เลขใบแจ้งซ่อม / ใบสั่งงาน</td><td style={cell}>{permit.work_order_no || '—'}</td>
            <td style={label}>จำนวนผู้ปฏิบัติงาน</td><td style={cell}>{permit.workers ? `${permit.workers} คน` : '—'}</td>
          </tr>
          <tr>
            <td style={label}>พื้นที่ปฏิบัติงาน</td><td style={cell} colSpan={3}>{permit.area}</td>
          </tr>
          <tr>
            <td style={label}>เริ่มงาน</td><td style={cell}>{fmt(permit.start_at)}</td>
            <td style={label}>สิ้นสุดงาน</td><td style={cell}>{fmt(permit.end_at)}</td>
          </tr>
          <tr>
            <td style={label}>ลักษณะงานโดยละเอียด</td>
            <td style={{ ...cell, whiteSpace: 'pre-wrap' }} colSpan={3}>{permit.detail || '—'}</td>
          </tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td style={head}>3. อุปกรณ์คุ้มครองความปลอดภัยส่วนบุคคล (PPE)</td></tr>
          <tr>
            <td style={cell}>
              {ppe.length === 0 ? (
                <div>ไม่ได้กำหนดไว้</div>
              ) : (
                <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '3px 14px' }}>
                  {ppe.map((item) => <div key={item}>{box(true)} {item}</div>)}
                </div>
              )}
            </td>
          </tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td style={head}>4. เงื่อนไขพิเศษ (ทำเครื่องหมายบนกระดาษ)</td></tr>
          <tr>
            <td style={cell}>
              <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '3px 14px' }}>
                {SPECIAL_CONDITIONS.map((c) => <div key={c}>{box(false)} {c}</div>)}
              </div>
            </td>
          </tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td style={head}>5. ข้อมูลฉุกเฉิน</td></tr>
          <tr><td style={cell}>
            <div style={blank} /><div style={blank} /><div style={{ ...blank, borderBottom: 'none' }} />
          </td></tr>
        </tbody>
      </table>

      <table style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', marginTop: 8 }}>
        <tbody>
          <tr><td colSpan={3} style={head}>6. การอนุมัติ</td></tr>
          <tr>
            <td style={{ ...label, width: '34%' }}>ตำแหน่ง</td>
            <td style={{ ...label, width: '36%' }}>ชื่อ / วันเวลาที่อนุมัติ</td>
            <td style={{ ...label, width: '30%' }}>ลายเซ็น</td>
          </tr>
          <tr>
            <td style={cell}>ผู้ขออนุญาต ({permit.requester_dept || 'ผู้ขอ'})</td>
            <td style={cell}>&nbsp;</td>
            <td style={{ ...cell, height: 34 }}>&nbsp;</td>
          </tr>
          {steps.map((step) => {
            const done = approvedBy(step);
            return (
              <tr key={step}>
                <td style={cell}>{ROLE_LABEL[step]}</td>
                <td style={cell}>{done ? `${done.name} — ${fmt(done.at)}` : ' '}</td>
                <td style={{ ...cell, height: 34 }}>&nbsp;</td>
              </tr>
            );
          })}
          <tr>
            <td style={cell}>ผู้รับเหมา (รับทราบเงื่อนไข)</td>
            <td style={cell}>&nbsp;</td>
            <td style={{ ...cell, height: 34 }}>&nbsp;</td>
          </tr>
        </tbody>
      </table>
    </div>
  );
}
