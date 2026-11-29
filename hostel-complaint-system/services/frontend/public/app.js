const account = document.querySelector('#account');
const dashboard = document.querySelector('#dashboard');
const login = document.querySelector('#login');
const register = document.querySelector('#register');
const complaint = document.querySelector('#complaint');
const signOut = document.querySelector('#sign-out');
const switchMode = document.querySelector('#switch-mode');
const categories = complaint.elements.categoryId;
let token = sessionStorage.getItem('hostel-token');
let categoryNames = new Map();
let canManageComplaints = false;
const statusLabels = {
  open: 'Open',
  assigned: 'Assigned',
  in_progress: 'In progress',
  resolved: 'Resolved',
  closed: 'Closed'
};

const nextStatus = {
  open: 'assigned',
  assigned: 'in_progress',
  in_progress: 'resolved',
  resolved: 'closed'
};

function notify(text = '', error = false) {
  const message = document.querySelector('#message');
  message.textContent = text;
  message.hidden = !text;
  message.classList.toggle('error', error);
}

function endSession() {
  token = null;
  canManageComplaints = false;
  sessionStorage.removeItem('hostel-token');
  dashboard.hidden = signOut.hidden = true;
  account.hidden = false;
  complaint.reset();
  document.querySelector('#complaints').replaceChildren();
}

async function api(path, body, method = body ? 'POST' : 'GET') {
  const requestToken = token;
  const headers = {};
  if (requestToken) headers.authorization = `Bearer ${requestToken}`;
  if (body) headers['content-type'] = 'application/json';
  const response = await fetch(`/api${path}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined
  });

  const data = await response.json();
  if (!response.ok) {
    if (response.status === 401 && requestToken && requestToken === token) endSession();
    throw new Error(data.error || 'Request failed');
  }
  return data;
}

function setMode(isRegister) {
  login.hidden = isRegister;
  register.hidden = !isRegister;
  document.querySelector('#account-heading').textContent = isRegister ? 'Create a student account' : 'Sign in';
  document.querySelector('#account-description').textContent = isRegister
    ? 'Use the room ID assigned to you by your hostel.'
    : 'Use your hostel account to access the portal.';
  switchMode.textContent = isRegister ? 'Back to sign in' : 'Create a student account';
}

function badge(label, tone) {
  const element = document.createElement('span');
  element.className = 'badge';
  element.dataset.tone = tone;
  element.textContent = label;
  return element;
}

function addStatusEditor(row, item) {
  const update = document.createElement('button');
  update.type = 'button';
  update.className = 'secondary complaint-update';
  update.textContent = 'Update status';
  row.append(update);

  update.addEventListener('click', async () => {
    update.disabled = true;
    const requestToken = token;
    const form = document.createElement('form');
    form.className = 'complaint-status-form';
    const status = document.createElement('select');
    status.name = 'status';
    status.required = true;
    const placeholder = new Option('Select next status', '', true, true);
    placeholder.disabled = true;
    const target = nextStatus[item.status];
    status.append(placeholder, new Option(statusLabels[target], target));
    const statusLabel = document.createElement('label');
    statusLabel.append('Status', status);
    form.append(statusLabel);

    let staff;
    try {
      if (target === 'assigned' && !item.assignedStaffId) {
        const members = await api(`/staff?categoryId=${item.categoryId}`);
        if (requestToken !== token || !row.isConnected) return;
        if (!members.length) throw new Error('No staff are available for this complaint category.');
        staff = document.createElement('select');
        staff.name = 'staffId';
        staff.required = true;
        const prompt = new Option('Select a staff member', '', true, true);
        prompt.disabled = true;
        staff.append(prompt, ...members.map(member => new Option(member.name, member.id)));
        const label = document.createElement('label');
        label.append('Assign staff', staff);
        form.prepend(label);
      }
    } catch (err) {
      if (requestToken === token) notify(err.message, true);
      update.disabled = false;
      return;
    }

    const save = document.createElement('button');
    save.textContent = 'Save status';
    const cancel = document.createElement('button');
    cancel.type = 'button';
    cancel.className = 'secondary';
    cancel.textContent = 'Cancel';
    cancel.addEventListener('click', () => {
      form.remove();
      update.hidden = update.disabled = false;
      update.focus();
    });
    form.append(save, cancel);
    update.hidden = true;
    row.append(form);
    (staff || status).focus();

    form.addEventListener('submit', async event => {
      event.preventDefault();
      form.querySelectorAll('button, select').forEach(control => { control.disabled = true; });
      try {
        const path = `/complaints/${item.id}`;
        if (staff) await api(`${path}/assignment`, { staffId: Number(staff.value) }, 'PUT');
        if (requestToken !== token) return;
        await api(`${path}/status`, { status: target }, 'PATCH');
      } catch (err) {
        if (requestToken === token) notify(err.message, true);
        form.querySelectorAll('button, select').forEach(control => { control.disabled = false; });
        return;
      }
      if (requestToken !== token) return;
      form.remove();
      notify(`Complaint #${item.id} updated to ${statusLabels[target]}.`);
      refreshComplaints().catch(err => notify(err.message, true));
    });
  });
}

async function refreshComplaints() {
  const requestToken = token;
  const complaints = await api('/complaints');
  if (requestToken !== token) return;
  const complete = complaints.filter(({ status }) => status === 'resolved' || status === 'closed').length;
  document.querySelector('#total-count').textContent = complaints.length;
  document.querySelector('#active-count').textContent = complaints.length - complete;
  document.querySelector('#complete-count').textContent = complete;
  document.querySelector('#empty').hidden = complaints.length > 0;
  const rows = document.createDocumentFragment();
  for (const item of complaints) {
    const row = document.createElement('li');
    const title = document.createElement('h3');
    const meta = document.createElement('small');
    const description = document.createElement('p');
    const badges = document.createElement('div');
    title.textContent = item.title;
    const category = categoryNames.get(item.categoryId) || `Category ${item.categoryId}`;
    meta.textContent = `#${item.id} · ${category}`;
    description.textContent = item.description;
    badges.className = 'badges';
    badges.append(
      badge(statusLabels[item.status] || item.status, item.status),
      badge(`${item.priority[0].toUpperCase()}${item.priority.slice(1)} priority`, item.priority)
    );
    row.append(meta, title, description, badges);
    if (canManageComplaints && nextStatus[item.status]) addStatusEditor(row, item);
    rows.append(row);
  }
  document.querySelector('#complaints').replaceChildren(rows);
}

async function openDashboard() {
  const [user, available] = await Promise.all([api('/users/me'), api('/categories')]);
  categoryNames = new Map(available.map(({ id, name }) => [id, name]));
  const isStudent = user.role === 'student';
  canManageComplaints = ['warden', 'admin'].includes(user.role);
  document.querySelector('#create-complaint').hidden = !isStudent;
  document.querySelector('#dashboard-heading').textContent = `Welcome, ${user.name}`;
  document.querySelector('#room').hidden = !isStudent;
  document.querySelector('#room').textContent = `Room ID ${user.roomId ?? 'unassigned'}`;
  document.querySelector('#complaints-heading').textContent = isStudent ? 'My complaints' : 'All complaints';
  categories.replaceChildren(...available.map(({ id, name }) => new Option(name, id)));
  await refreshComplaints();
  account.hidden = true;
  dashboard.hidden = signOut.hidden = false;
}

function onSubmit(form, action) {
  form.addEventListener('submit', async event => {
    event.preventDefault();
    const button = form.querySelector('button');
    button.disabled = true;
    notify();
    try {
      await action(Object.fromEntries(new FormData(form)));
    } catch (err) {
      notify(err.message, true);
    } finally {
      button.disabled = false;
    }
  });
}

onSubmit(login, async values => {
  const result = await api('/auth/login', values);
  token = result.token;
  sessionStorage.setItem('hostel-token', token);
  try {
    await openDashboard();
    login.reset();
  } catch (err) {
    endSession();
    throw err;
  }
});

onSubmit(register, async values => {
  await api('/auth/register', { ...values, roomId: Number(values.roomId) });
  register.reset();
  login.elements.email.value = values.email;
  setMode(false);
  notify('Account created. Sign in to submit a complaint.');
});

onSubmit(complaint, async values => {
  const saved = await api('/complaints', { ...values, categoryId: Number(values.categoryId) });
  complaint.reset();
  notify(`Complaint #${saved.id} submitted.`);
  await refreshComplaints();
});

switchMode.addEventListener('click', () => {
  notify();
  setMode(register.hidden);
});
signOut.addEventListener('click', () => {
  endSession();
  setMode(false);
  notify();
});
document.querySelector('#refresh').addEventListener('click', () => {
  notify();
  refreshComplaints().catch(err => notify(err.message, true));
});

if (token) openDashboard().catch(err => {
  endSession();
  notify(err.message, true);
});
