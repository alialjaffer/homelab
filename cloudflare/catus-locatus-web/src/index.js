// The route owns the whole hostname, so /api/* is proxied to the tunnel origin.
export default {
  fetch(request) {
    return fetch(request);
  },
};
