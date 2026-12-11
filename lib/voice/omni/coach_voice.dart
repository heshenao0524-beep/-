/// Shared by all user-facing coach sessions, including manual text/audio turns.
const coachRealtimeModel = 'qwen3.8-omni-flash-realtime';
const coachRealtimeVoice = 'Tina';
const coachRealtimeHost = 'maas.qianwenaiapi.com';
const coachRealtimeUrl =
    'wss://$coachRealtimeHost/api-ws/v1/realtime?model=$coachRealtimeModel';
