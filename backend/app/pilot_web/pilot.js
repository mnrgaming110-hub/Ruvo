const get = id => document.getElementById(id);
const status = text => { get('status').textContent = text; };
const money = amount => 'Rs. ' + amount.toLocaleString('en-LK');
const api = async (path, { body } = {}) => {
  const headers = {};
  if (body) headers['Content-Type'] = 'application/json';
  const response = await fetch(path, {
    method: body ? 'POST' : 'GET', headers,
    ...(body ? { body: JSON.stringify(body) } : {})
  });
  const result = await response.json();
  if (!response.ok) {
    const error = new Error(typeof result.detail === 'string' ? result.detail : 'Check the fields and try again.');
    error.status = response.status;
    throw error;
  }
  return result;
};

function form(id, callback) {
  get(id).addEventListener('submit', async event => {
    event.preventDefault();
    const button = event.submitter || get(id).querySelector('button[type="submit"]');
    const data = Object.fromEntries(new FormData(event.currentTarget));
    button.disabled = true;
    status('');
    try {
      await callback(data);
    } catch (error) {
      status(error.message);
    } finally {
      button.disabled = false;
    }
  });
}

async function showMenu(id) {
  const endpoint = '/pilot/api/menu/' + id;
  const catalog = await api(endpoint);
  const quantities = [];
  let pin = {};
  get('title').textContent = catalog.rider + ' · Today’s menu';
  get('menu').hidden = false;
  if (/Android/i.test(navigator.userAgent)) {
    const fallback = encodeURIComponent(location.origin + location.pathname);
    get('app-rider').textContent = catalog.rider;
    get('order-app-link').href = 'intent://open#Intent;scheme=ruvoorder;'
      + 'package=com.blackdelivery.black_delivery_app.customer;'
      + 'S.browser_fallback_url=' + fallback + ';end';
    get('open-order-app').hidden = false;
  }
  get('delivery-fields').hidden = !catalog.available || !catalog.items.some(item => item.available);
  if (catalog.closed_reason === 'cutoff') status('Orders are closed for today.');
  else if (!catalog.available) status('This rider is unavailable right now.');
  else if (!catalog.items.length) status('There are no dishes listed right now.');
  else if (catalog.cutoff) status('Order before ' + catalog.cutoff + ' Sri Lanka time.');
  const stop = get('pickup-stop');
  const address = get('checkout').elements.address;
  if (catalog.pickup_stops.length) {
    get('fulfillment-label').hidden = false;
    for (const name of catalog.pickup_stops) stop.add(new Option(name, name));
    get('fulfillment').addEventListener('change', () => {
      const pickup = get('fulfillment').value === 'pickup';
      get('pickup-fields').hidden = !pickup;
      get('door-fields').hidden = pickup;
      stop.disabled = !pickup;
      stop.required = pickup;
      address.disabled = pickup;
      address.required = !pickup;
      get('order-note').textContent = pickup
        ? 'The rider confirms your pickup in WhatsApp.'
        : 'Delivery is included. The rider confirms your order in WhatsApp.';
    });
  }
  const selected = () => quantities.filter(row => Number(row.input.value) > 0)
    .map(row => ({id: row.item.id, price: row.item.price, quantity: Number(row.input.value)}));
  const update = () => {
    get('subtotal').textContent = money(selected().reduce((sum, row) => sum + row.price * row.quantity, 0));
    get('whatsapp').hidden = true;
  };
  for (const item of catalog.items) {
    const row = document.createElement('div');
    row.className = 'dish';
    const content = document.createElement('div');
    const name = document.createElement('strong');
    name.textContent = item.name;
    const price = document.createElement('p');
    price.textContent = money(item.price) + (item.available ? '' : ' · Sold out')
      + (item.offer_label ? ' · ' + item.offer_label : '');
    content.append(name, price);
    const label = document.createElement('label');
    label.textContent = 'Qty';
    const input = document.createElement('input');
    Object.assign(input, {type: 'number', min: '0', max: '10', value: '0', disabled: !catalog.available || !item.available});
    input.setAttribute('aria-label', 'Quantity for ' + item.name);
    input.addEventListener('input', update);
    quantities.push({input, item});
    label.append(input);
    row.append(content, label);
    get('dishes').append(row);
  }
  get('locate').addEventListener('click', () => {
    if (!navigator.geolocation) { status('Location is unavailable here. Enter your address and a landmark.'); return; }
    navigator.geolocation.getCurrentPosition(position => {
      pin = { latitude: position.coords.latitude, longitude: position.coords.longitude };
      get('pin').textContent = 'Location attached.';
      get('whatsapp').hidden = true;
    }, () => status('Could not get your location. You can still enter your address and a landmark.'), {timeout: 8000});
  });
  get('checkout').addEventListener('input', () => { get('whatsapp').hidden = true; });
  form('checkout', async data => {
    const items = selected();
    if (!items.length) throw new Error('Choose at least one dish.');
    const location = data.pickup_stop ? {} : pin;
    const reply = await api(endpoint + '/requests', {body: {...data, ...location, items}});
    const link = get('whatsapp');
    link.href = reply.whatsapp_url;
    link.hidden = false;
    link.focus();
  });
}

async function showDelivery() {
  get('title').textContent = 'Private delivery request';
  const id = location.hash.slice(1);
  if (!/^[A-Za-z0-9_-]{24}$/.test(id)) throw new Error('Open the private link from the order message.');
  let email;
  const load = async () => {
    const order = await api('/pilot/api/delivery', {body: {id}});
    get('sign-in').hidden = true;
    get('private-order').hidden = false;
    get('customer').textContent = order.name;
    const pickup = Boolean(order.pickup_stop);
    get('address').textContent = pickup ? 'Boarding pickup · ' + order.pickup_stop : 'Door delivery · ' + order.address;
    const query = pickup ? order.pickup_stop : order.latitude === null ? order.address : order.latitude + ',' + order.longitude;
    get('maps').href = 'https://www.google.com/maps/search/?api=1&query=' + encodeURIComponent(query);
    for (const item of order.items) {
      const row = document.createElement('li');
      row.textContent = item.quantity + ' × ' + item.name;
      get('ordered-items').append(row);
    }
    const total = order.subtotal + (order.fee || 0);
    get('food-total').textContent = 'Total · ' + money(total);
    form('reply', async () => {
      const handoff = pickup ? 'Pickup at ' + order.pickup_stop : 'Delivery included';
      const payment = pickup ? ' cash at pickup.' : ' cash on delivery.';
      const text = 'Confirmed. ' + handoff + '. Total: ' + money(total) + payment;
      const link = get('reply-link');
      link.href = 'https://wa.me/?text=' + encodeURIComponent(text);
      link.hidden = false;
      link.focus();
    });
  };
  try { await load(); return; }
  catch (error) { if (error.status !== 401) throw error; }
  get('sign-in').hidden = false;
  form('request-code', async data => {
    await api('/api/auth/request-email-otp', {body: {...data, role: 'driver', mode: 'login'}});
    email = data.email;
    get('verify-code').hidden = false;
    get('verify-code').elements.otp.focus();
    status('Enter the code sent to your email.');
  });
  form('verify-code', async data => {
    await api('/pilot/api/rider-login', {body: {email, otp: data.otp}});
    await load();
  });
}

const menu = /^\/pilot\/menu\/(\d+)$/.exec(location.pathname);
(menu ? showMenu(menu[1]) : showDelivery()).catch(error => status(error.message));
