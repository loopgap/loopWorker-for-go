import { useMemo, useState } from 'react';
import {
  AlertCircle,
  ArrowUpRight,
  Check,
  Clipboard,
  Clock3,
  LoaderCircle,
  Search,
  Shield,
  ShieldCheck,
  Signal,
} from 'lucide-react';
import './TaskBoard.css';

const lanes = [
  { id: 'pending', title: 'Ready', states: ['pending', 'queued'], icon: Clock3 },
  { id: 'running', title: 'In progress', states: ['running', 'retrying'], icon: LoaderCircle },
  { id: 'attention', title: 'Needs attention', states: ['failed', 'dead_letter'], icon: AlertCircle },
  { id: 'done', title: 'Done', states: ['completed', 'cancelled'], icon: Check },
];

const priorityLabels = ['Low', 'Normal', 'High', 'Critical'];

function taskLane(task) {
  return lanes.find((lane) => lane.states.includes(task.state)) || lanes[0];
}

function formatAge(value) {
  if (!value) return 'Just now';
  const elapsed = Math.max(0, Date.now() - new Date(value).getTime());
  if (!Number.isFinite(elapsed)) return 'Recently';
  const minutes = Math.floor(elapsed / 60000);
  if (minutes < 1) return 'Just now';
  if (minutes < 60) return `${minutes}m ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ago`;
  return `${Math.floor(hours / 24)}d ago`;
}

function TaskCard({ task, onSelect }) {
  const priority = Number.isInteger(task.priority) ? task.priority : 1;
  const description = task.input
    ? task.input_encoding === 'base64'
      ? 'Binary input'
      : task.input.replace(/\s+/g, ' ').trim()
    : 'No input provided';

  return (
    <button
      className="task-card"
      type="button"
      onClick={() => onSelect(task)}
      aria-label={`Open ${task.type} task ${task.id}, ${task.state}`}
    >
      <span className="task-card__meta">
        <span className={`task-card__priority task-card__priority--${priority}`}>
          <span aria-hidden="true" />
          {priorityLabels[priority] || 'Normal'} priority
        </span>
        <span className={`task-card__state task-card__state--${task.state || 'pending'}`}>
          {String(task.state || 'pending').replaceAll('_', ' ').toUpperCase()}
        </span>
      </span>
      <span className="task-card__title">{task.type || 'Untitled task'}</span>
      <span className="task-card__description">{description}</span>
      {task.error && <span className="task-card__error">{task.error}</span>}
      <span className="task-card__footer">
        <span className="task-card__owner" title={task.owner || 'Unassigned'}>
          <span className="task-card__avatar" aria-hidden="true">
            {(task.owner || 'L').slice(0, 1).toUpperCase()}
          </span>
          {task.owner ? task.owner.slice(0, 12) : 'Legacy task'}
        </span>
        <span className="task-card__age">{formatAge(task.created_at)}</span>
      </span>
      <span className="task-card__id">{task.id}</span>
    </button>
  );
}

export default function TaskBoard({
  tasks = [],
  loading = false,
  error = '',
  scope = 'own_tasks',
  truncated = false,
  maxNodes,
  onRefresh,
  onSelectTask,
  onCreateTask,
}) {
  const [query, setQuery] = useState('');
  const [filter, setFilter] = useState('all');
  const [shareState, setShareState] = useState('idle');
  const visibleTasks = useMemo(() => {
    const needle = query.trim().toLowerCase();
    return tasks.filter((task) => {
      if (filter !== 'all' && taskLane(task).id !== filter) return false;
      if (!needle) return true;
      return [task.type, task.id, task.owner, task.error]
        .some((value) => String(value || '').toLowerCase().includes(needle));
    });
  }, [tasks, query, filter]);

  const shareBoard = async () => {
    const url = new URL(window.location.href);
    url.searchParams.set('view', 'board');
    try {
      await navigator.clipboard.writeText(url.toString());
      setShareState('copied');
    } catch {
      setShareState('unavailable');
    }
    window.setTimeout(() => setShareState('idle'), 2200);
  };

  return (
    <main className="task-board" aria-label="Task board">
      <div className="task-board__topline">
        <div className="task-board__heading">
          <div className="task-board__eyebrow"><Signal size={14} aria-hidden="true" /> Live workspace</div>
          <h2>Task board</h2>
          <p>One view of the work moving through this LoopWorker instance.</p>
        </div>
        <div className="task-board__actions">
          <span className={`task-board__scope ${scope === 'all' ? 'task-board__scope--team' : ''}`}>
            {scope === 'all' ? <ShieldCheck size={15} aria-hidden="true" /> : <Shield size={15} aria-hidden="true" />}
            {scope === 'all' ? 'All tasks' : 'My tasks'}
          </span>
          <button className="task-board__button task-board__button--quiet" type="button" onClick={shareBoard}>
            {shareState === 'copied' ? <Check size={16} aria-hidden="true" /> : <Clipboard size={16} aria-hidden="true" />}
            {shareState === 'copied' ? 'Link copied' : shareState === 'unavailable' ? 'Copy unavailable' : 'Share view'}
          </button>
          <button className="task-board__button task-board__button--primary" type="button" onClick={onCreateTask}>
            New task <ArrowUpRight size={16} aria-hidden="true" />
          </button>
        </div>
      </div>

      <div className="task-board__toolbar">
        <label className="task-board__search">
          <Search size={17} aria-hidden="true" />
          <span className="sr-only">Search tasks</span>
          <input value={query} onChange={(event) => setQuery(event.target.value)} placeholder="Search tasks or owners" />
        </label>
        <div className="task-board__filters" role="group" aria-label="Filter task lanes">
          <button type="button" className={filter === 'all' ? 'is-active' : ''} aria-pressed={filter === 'all'} onClick={() => setFilter('all')}>All</button>
          {lanes.map((lane) => (
            <button key={lane.id} type="button" className={filter === lane.id ? 'is-active' : ''} aria-pressed={filter === lane.id} onClick={() => setFilter(lane.id)}>
              {lane.title}
            </button>
          ))}
        </div>
        <button className="task-board__refresh" type="button" onClick={onRefresh} disabled={loading} aria-label="Refresh tasks">
          <LoaderCircle size={16} className={loading ? 'is-spinning' : ''} aria-hidden="true" />
          {loading ? 'Syncing' : 'Sync'}
        </button>
      </div>

      <p className="task-board__access-note">
        {scope === 'all'
          ? 'Team view · everyone opening this view still needs a credential with access to all tasks.'
          : 'This view follows your API key permissions. Sharing the link does not grant access to other tasks.'}
      </p>

      {truncated && (
        <p className="task-board__access-note" role="status">
          Showing a limited task list (up to {maxNodes || 'the configured limit'} tasks). Increase graph_max_nodes to include more.
        </p>
      )}

      {error && <div className="task-board__error" role="alert">{error}</div>}

      <section className="task-board__lanes" aria-label="Tasks by status" aria-busy={loading}>
        {lanes.map((lane) => {
          const laneTasks = visibleTasks.filter((task) => taskLane(task).id === lane.id);
          const Icon = lane.icon;
          return (
            <section className={`task-lane task-lane--${lane.id}`} key={lane.id} aria-labelledby={`lane-${lane.id}`}>
              <header className="task-lane__header">
                <span className="task-lane__name"><Icon size={16} aria-hidden="true" /> <span id={`lane-${lane.id}`}>{lane.title}</span></span>
                <span className="task-lane__count" aria-label={`${laneTasks.length} tasks`}>{laneTasks.length}</span>
              </header>
              <div className="task-lane__list">
                {laneTasks.map((task) => <TaskCard key={task.id} task={task} onSelect={onSelectTask} />)}
                {!loading && laneTasks.length === 0 && (
                  <div className="task-lane__empty">{query ? 'No matching tasks' : 'Nothing here yet'}</div>
                )}
                {loading && laneTasks.length === 0 && <div className="task-lane__skeleton" aria-label="Loading tasks" />}
              </div>
            </section>
          );
        })}
      </section>
    </main>
  );
}
