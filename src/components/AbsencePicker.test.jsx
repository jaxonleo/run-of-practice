import { describe, it, expect, vi, beforeEach } from 'vitest'
import { render, screen, fireEvent, waitFor, within } from '@testing-library/react'
import AbsencePicker from './AbsencePicker.jsx'
import { fetchPlannedAbsences, fetchPlannedPartials, createPlannedAbsence, deletePlannedAbsence, setPlannedAttendance } from '../supabase.js'

vi.mock('../supabase.js', () => ({
  fetchPlannedAbsences: vi.fn(),
  createPlannedAbsence: vi.fn(),
  deletePlannedAbsence: vi.fn(),
  fetchPlannedPartials: vi.fn(),
  setPlannedAttendance: vi.fn(),
}))

const team = {
  id: 't1',
  players: [
    { id: 'p1', firstName: 'Alex', lastName: 'One' },
    { id: 'p2', firstName: 'Blair', lastName: 'Two' },
  ],
}
const practice = { id: 'prac1', teamId: 't1' }
const data = { teams: [team], practices: [] }

function renderPicker(onClose = vi.fn()) {
  render(<AbsencePicker data={data} coachId="coach1" mode="pickPlayersForPractice" practice={practice} team={team} onClose={onClose} />)
  return onClose
}

describe('AbsencePicker (pickPlayersForPractice mode)', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    fetchPlannedAbsences.mockResolvedValue([])
    fetchPlannedPartials.mockResolvedValue([])
    setPlannedAttendance.mockResolvedValue({ error: null })
  })

  it('renders the roster and disables Save until the existing absences have loaded', async () => {
    renderPicker()
    expect(screen.getByText('Alex One')).toBeInTheDocument()
    expect(screen.getByText('Blair Two')).toBeInTheDocument()
    expect(screen.getByText('Save')).toBeDisabled()
    await waitFor(() => expect(screen.getByText('Save')).not.toBeDisabled())
  })

  const choose = (name, label) => fireEvent.click(within(screen.getByRole('radiogroup', { name })).getByText(label))

  it('offers four choices, and saves only what changed', async () => {
    fetchPlannedAbsences.mockResolvedValue([{ practice_id: 'prac1', player_id: 'p2' }])
    const onClose = renderPicker()
    await waitFor(() => expect(screen.getByText('Save')).not.toBeDisabled())
    expect(within(screen.getByRole('radiogroup', { name: 'Blair Two' })).getByRole('radio', { checked: true })).toHaveTextContent('Out')

    choose('Alex One', 'Late')
    fireEvent.click(screen.getByText('Save'))

    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1))
    expect(setPlannedAttendance).toHaveBeenCalledWith([{ practice_id: 'prac1', player_id: 'p1', status: 'late' }])
  })

  it('falls back to coming and out when the database has no late or early yet', async () => {
    fetchPlannedPartials.mockResolvedValue(null)
    createPlannedAbsence.mockResolvedValue({ error: null })
    const onClose = renderPicker()
    await waitFor(() => expect(screen.getByText('Save')).not.toBeDisabled())
    expect(screen.queryByText('Late')).toBeNull()

    choose('Alex One', 'Out')
    fireEvent.click(screen.getByText('Save'))
    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1))
    expect(createPlannedAbsence).toHaveBeenCalledWith('prac1', 'p1', 'coach1', null)
    expect(setPlannedAttendance).not.toHaveBeenCalled()
  })

  // Regression test for this session's fix: setPlannedAbsences/createPlannedAbsence/
  // deletePlannedAbsence errors used to be discarded entirely -- a rejected write
  // looked identical to success and the modal closed anyway. Now a failed write
  // must surface a real error and keep the modal open.
  it('shows an error and does not close when a write fails', async () => {
    setPlannedAttendance.mockResolvedValue({ error: { message: 'RLS rejected it' } })
    const onClose = renderPicker()
    await waitFor(() => expect(screen.getByText('Save')).not.toBeDisabled())

    choose('Alex One', 'Out')
    fireEvent.click(screen.getByText('Save'))

    await waitFor(() => expect(screen.getByText("Couldn't save. Please try again.")).toBeInTheDocument())
    expect(onClose).not.toHaveBeenCalled()
  })

  // Regression test for this session's useRef reentrancy fix: two synchronous
  // clicks (before the first write's promise has resolved, and before React
  // has re-rendered `disabled`) used to both pass the `if (saving) return`
  // check. Only the first should ever start writing.
  it('only processes one save pass when clicked twice before the first resolves', async () => {
    setPlannedAttendance.mockReturnValue(new Promise(() => {}))
    renderPicker()
    await waitFor(() => expect(screen.getByText('Save')).not.toBeDisabled())
    choose('Alex One', 'Out')

    const saveButton = screen.getByText('Save')
    fireEvent.click(saveButton)
    fireEvent.click(saveButton)

    expect(setPlannedAttendance).toHaveBeenCalledTimes(1)
  })
})
