import { useMemo, useState } from 'react'
import { useStore } from '../store'
import { Avatar, Modal, canManageProject, useMembers } from './common'

// プロジェクトのメンバー（招待制）
//   追加・削除ができるのは、プロジェクトを作った人と管理者
export default function ProjectMembersModal({ project, onClose }) {
  const { state, me, meId, actions } = useStore()
  const everyone = useMembers()
  const [pick, setPick] = useState('')
  const manage = canManageProject(project, me)

  const memberIds = useMemo(() => new Set(Object.values(state.project_members)
    .filter(m => m.project_id === project.id).map(m => m.user_id)), [state.project_members, project.id])
  const members = everyone.filter(m => memberIds.has(m.id))
    .sort((a, b) => (b.id === project.created_by) - (a.id === project.created_by))
  const others = everyone.filter(m => !memberIds.has(m.id))
  const admins = everyone.filter(m => m.is_admin && !memberIds.has(m.id))

  const openTasks = uid => Object.values(state.tasks)
    .filter(t => t.project_id === project.id && t.assignee_id === uid && !t.completed).length

  const add = () => {
    if (!pick) return
    actions.addProjectMember(project.id, pick)
    setPick('')
  }
  const remove = m => {
    const n = openTasks(m.id)
    const msg = `${m.name} さんをこのプロジェクトから外します。` +
      (n ? `\n担当している未完了のタスクが ${n} 件あります（担当者はそのまま残りますが、本人からは見えなくなります）。` : '') +
      '\nよろしいですか？'
    if (confirm(msg)) actions.removeProjectMember(project.id, m.id)
  }
  const leave = () => {
    if (confirm(`「${project.name}」から抜けます。もう一度入るには、作成者か管理者に追加してもらう必要があります。よろしいですか？`)) {
      actions.removeProjectMember(project.id, meId)
      onClose()
    }
  }

  return (
    <Modal title={`メンバー：${project.name}`} onClose={onClose} width={480}>
      <p className="small muted" style={{ marginTop: 0 }}>
        このプロジェクトとタスクは、ここにいるメンバーにだけ表示されます。
        {manage ? '' : 'メンバーの追加・削除は、プロジェクトを作った人と管理者ができます。'}
      </p>

      {manage && (
        <div className="row-gap member-add">
          <select className="input grow" value={pick} onChange={e => setPick(e.target.value)} disabled={!others.length}>
            <option value="">{others.length ? '追加する人を選ぶ' : '全員がメンバーです'}</option>
            {others.map(m => <option key={m.id} value={m.id}>{m.name}（{m.email}）</option>)}
          </select>
          <button type="button" className="btn btn-primary" onClick={add} disabled={!pick}>追加</button>
        </div>
      )}

      <div className="member-list">
        {members.map(m => (
          <div key={m.id} className="member">
            <Avatar user={m} size={30} />
            <div className="grow">
              <div>
                {m.name}
                {m.id === meId && <span className="muted small">（自分）</span>}
                {m.id === project.created_by && <span className="tag">作成者</span>}
                {m.is_admin && <span className="tag">管理者</span>}
              </div>
              <div className="muted small">{m.email}</div>
            </div>
            {manage && m.id !== project.created_by && m.id !== meId && (
              <button type="button" className="btn btn-sm" onClick={() => remove(m)}>外す</button>
            )}
          </div>
        ))}
        {!members.length && <p className="muted small">メンバーがいません</p>}
      </div>

      {admins.length > 0 && (
        <p className="small muted">管理者（{admins.map(a => a.name).join('、')}）は、メンバーでなくてもすべてのプロジェクトを見られます。</p>
      )}

      {!manage && memberIds.has(meId) && project.created_by !== meId && (
        <div className="modal-foot-inline">
          <button type="button" className="btn btn-danger-ghost" onClick={leave}>このプロジェクトから抜ける</button>
        </div>
      )}
    </Modal>
  )
}
